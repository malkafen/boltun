import BoltunKit
import BoltunMarkup
import Foundation
import Observation

struct PendingUpload: Identifiable, Equatable, Sendable {
    enum State: Equatable, Sendable {
        case uploading
        case uploaded(FileInfo)
        case failed
    }

    var id = UUID()
    var filename: String
    var size: Int64
    var state: State

    var fileInfo: FileInfo? {
        if case .uploaded(let info) = state { return info }
        return nil
    }
}

@MainActor
@Observable
final class ComposerState {
    let target: ComposerTarget
    let session: ServerSession
    private(set) var text = ""
    private(set) var cursor = 0
    private(set) var textRevision = 0
    var uploads: [PendingUpload] = []
    private(set) var editingPostId: String?
    private var matches: [AutocompleteSuggestion] = []
    private var commandRequest: CommandScope?
    @ObservationIgnored private var commands: [AutocompleteSuggestion] = []
    @ObservationIgnored private var completeWhenLoaded = false
    var selectedIndex = 0
    private(set) var query: AutocompleteQuery?
    private(set) var pendingSends = 0
    private(set) var isExecutingCommand = false
    private var deferredPosts: [DeferredPost] = []

    private struct DeferredPost {
        var text: String
        var uploads: [PendingUpload]
        var priority: PostPriority
        var burnOnRead: Bool
    }
    private(set) var focusRevision = 0
    private(set) var preview: [MessageBlock]?
    var editorHeight: CGFloat = 20
    private(set) var priority = PostPriority()
    private(set) var burnOnRead = false {
        didSet { if oldValue != burnOnRead { updateDraft() } }
    }

    @ObservationIgnored private var suggestionTask: Task<Void, Never>?
    @ObservationIgnored private var sendChain: Task<Void, Never>?
    @ObservationIgnored private var failedEdits: [String: (original: String, draft: String)] = [:]
    @ObservationIgnored private var draftBeforeEdit = "" {
        didSet { if editingPostId != nil { updateDraft() } }
    }
    @ObservationIgnored private let account: UUID
    @ObservationIgnored private var sendRevision = 0
    @ObservationIgnored var debounce: Duration = .milliseconds(90)
    @ObservationIgnored var onFormat: ((ComposerFormat) -> Void)?

    init(target: ComposerTarget, session: ServerSession) {
        self.target = target
        self.session = session
        self.account = session.client.cacheID
        let restored = session.draft(channelId: target.channelId, rootId: target.rootId)
        text = restored
        cursor = restored.utf16.count
    }

    private func updateDraft() {
        guard session.client.cacheID == account else { return }
        let draft = editingPostId == nil ? text : draftBeforeEdit
        session.updateDraft(burnOnRead ? "" : draft, channelId: target.channelId, rootId: target.rootId)
    }

    var maxLength: Int { session.config.maxPostSize }

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var remaining: Int { maxLength - text.count }

    var isOverLimit: Bool { remaining < 0 }

    var showsLimit: Bool { remaining < 200 }

    var isUploading: Bool { uploads.contains { $0.state == .uploading } }

    var uploadedFileIds: [String] { uploads.compactMap { $0.fileInfo?.id } }

    var burnOnReadUnavailable: Bool { editingPostId == nil && burnOnRead && !supportsBurnOnRead }

    var isSlashCommand: Bool {
        editingPostId == nil && trimmedText.hasPrefix("/") && !trimmedText.hasPrefix("//")
    }

    var hasDeferredPost: Bool { !deferredPosts.isEmpty }

    var canRestoreDeferredPost: Bool {
        editingPostId == nil && text.isEmpty && uploads.isEmpty && priority.isDefault && !burnOnRead && pendingSends == 0
    }

    func restoreDeferredPost() {
        guard hasDeferredPost, canRestoreDeferredPost else { return }
        let post = deferredPosts.removeFirst()
        burnOnRead = post.burnOnRead
        replaceText(post.text)
        uploads = post.uploads
        priority = post.priority
    }

    var commandWarning: String? {
        guard isSlashCommand else { return nil }
        if !uploads.isEmpty { return "Remove attachments to run a command." }
        if burnOnRead || !priority.isDefault { return "Turn off burn on read and priority to run a command." }
        if trimmedText.split(whereSeparator: \.isWhitespace).first?.lowercased() == "/leave" {
            if target.isThread { return "Use /leave in the channel, outside the thread." }
            if session.channels[target.channelId]?.type == .private { return "Use the channel menu to leave a private channel." }
        }
        return nil
    }

    var ephemeralReply: Post? {
        session.ephemeralPosts.last { $0.channelId == target.channelId && $0.rootId == target.rootId }
    }

    var canSend: Bool {
        guard !isPreviewing else { return false }
        guard !isOverLimit, !isExecutingCommand, session.channels[target.channelId]?.isArchived != true else { return false }
        if isSlashCommand { return pendingSends == 0 && trimmedText.count > 1 && commandWarning == nil }
        if editingPostId != nil { return !trimmedText.isEmpty }
        guard !isUploading, !burnOnReadUnavailable else { return false }
        return !trimmedText.isEmpty || !uploadedFileIds.isEmpty
    }

    struct CommandScope: Equatable {
        let account: UUID
        let teamId: String
    }

    var commandScope: CommandScope? {
        guard session.connection == .connected, !session.myId.isEmpty,
              session.currentChannelId == target.channelId, session.members[target.channelId] != nil,
              let channel = session.channels[target.channelId], !channel.isArchived else { return nil }
        let teamId = channel.teamId.isEmpty ? session.currentTeamId ?? "" : channel.teamId
        guard !teamId.isEmpty else { return nil }
        return CommandScope(account: session.client.cacheID, teamId: teamId)
    }

    var suggestions: [AutocompleteSuggestion] {
        if let commandRequest, commandRequest != commandScope { return [] }
        return matches
    }

    var hasSuggestions: Bool { !suggestions.isEmpty }

    var supportsPriority: Bool { !target.isThread && session.postPriorityEnabled && editingPostId == nil }

    var supportsBurnOnRead: Bool { !target.isThread && session.canSendBurnOnRead(channelId: target.channelId) && editingPostId == nil }

    var hasReadInfoLabels: Bool { supportsPriority && !priority.isDefault || supportsBurnOnRead && burnOnRead }

    func apply(priority newValue: PostPriority) {
        guard supportsPriority else { return }
        var resolved = newValue
        if !session.acknowledgementsEnabled { resolved.requestedAck = false }
        if !session.persistentNotificationsEnabled || resolved.priority != .urgent { resolved.persistentNotifications = false }
        priority = resolved
    }

    func clearPriority() {
        priority = PostPriority()
    }

    func setBurnOnRead(_ enabled: Bool) {
        guard !enabled || supportsBurnOnRead else { return }
        burnOnRead = enabled
    }

    var isLoadingCommands: Bool { commandRequest != nil && suggestionTask != nil }

    var keyContext: ComposerKeyContext {
        ComposerKeyContext(isEmpty: text.isEmpty, hasSuggestions: hasSuggestions,
                           isEditing: editingPostId != nil, isLoadingCommands: isLoadingCommands)
    }

    var isPreviewing: Bool { preview != nil }

    var previewText: String? {
        let message = trimmedText
        guard !message.isEmpty else { return nil }
        if editingPostId == nil && message.hasPrefix("/") {
            return message.hasPrefix("//") ? String(message.dropFirst()) : nil
        }
        return message
    }

    func showPreview(context: MarkupContext) {
        guard !isPreviewing, let previewText else { return }
        clearSuggestions()
        preview = MessageRenderer.render(previewText, context: context)
    }

    func requestFocus() {
        preview = nil
        focusRevision += 1
    }

    func userEdited(text newText: String, cursor newCursor: Int) {
        guard !isPreviewing else { return }
        let changed = newText != text
        text = newText
        if changed && editingPostId == nil { updateDraft() }
        cursor = newCursor
        refreshQuery()
        if changed && !newText.isEmpty && editingPostId == nil && !isSlashCommand {
            session.userTyping(channelId: target.channelId, parentId: target.rootId)
        }
    }

    func userMovedCursor(_ newCursor: Int) {
        guard !isPreviewing, newCursor != cursor else { return }
        cursor = newCursor
        refreshQuery()
    }

    func replaceText(_ newText: String, cursor newCursor: Int? = nil, saveDraft: Bool = true) {
        preview = nil
        text = newText
        if saveDraft && editingPostId == nil { updateDraft() }
        cursor = newCursor ?? (newText as NSString).length
        textRevision += 1
        refreshQuery()
    }

    @discardableResult
    func perform(_ command: ComposerCommand) -> Bool {
        guard !isPreviewing else { return true }
        switch command {
        case .send:
            submit()
            return true
        case .insertNewline, .passThrough:
            return false
        case .editLastPost:
            return editLastPost()
        case .selectPreviousSuggestion:
            selectedIndex = QuickSwitcher.moveSelection(selectedIndex, by: -1, count: suggestions.count)
            return true
        case .selectNextSuggestion:
            selectedIndex = QuickSwitcher.moveSelection(selectedIndex, by: 1, count: suggestions.count)
            return true
        case .acceptSuggestion:
            if isLoadingCommands {
                completeWhenLoaded = true
                return true
            }
            guard suggestions.indices.contains(selectedIndex) else { return false }
            accept(suggestions[selectedIndex])
            return true
        case .dismissSuggestions:
            clearSuggestions()
            return true
        case .cancelEdit:
            cancelEdit()
            return true
        }
    }

    func send() async {
        await submit()?.value
    }

    @discardableResult
    func submit() -> Task<Void, Never>? {
        guard canSend else { return nil }
        let message = trimmedText
        let operation: @MainActor () async -> Void
        if let postId = editingPostId {
            let original = session.posts[postId]?.message
            let restore = text
            let draft = draftBeforeEdit
            editingPostId = nil
            replaceText(draft)
            draftBeforeEdit = ""
            operation = { [weak self] in
                guard let self else { return }
                if await self.session.edit(postId: postId, message: message) {
                    self.failedEdits[postId] = nil
                    return
                }
                guard self.editingPostId == nil, self.text == draft else {
                    if self.editingPostId != postId, let original { self.failedEdits[postId] = (original, restore) }
                    return
                }
                self.failedEdits[postId] = nil
                self.draftBeforeEdit = draft
                self.editingPostId = postId
                self.replaceText(restore)
            }
        } else if isSlashCommand {
            clearSuggestions()
            let original = text
            let teamId = session.channels[target.channelId]?.teamId ?? ""
            let selectedTeamId = teamId.isEmpty ? session.currentTeamId ?? "" : teamId
            let account = session.client.cacheID
            isExecutingCommand = true
            operation = { [weak self] in
                guard let self else { return }
                defer { self.isExecutingCommand = false }
                guard self.session.client.cacheID == account else { return }
                let sent = await self.session.executeCommand(
                    message, channelId: self.target.channelId, teamId: selectedTeamId, rootId: self.target.rootId
                )
                guard sent else { return }
                if self.editingPostId != nil {
                    if self.draftBeforeEdit == original { self.draftBeforeEdit = "" }
                } else if self.text == original {
                    self.replaceText("")
                }
            }
        } else {
            let postText = message.hasPrefix("//") ? String(message.dropFirst()) : message
            let fileIds = uploadedFileIds
            let previousText = text
            let previousUploads = uploads
            let previousPriority = priority
            let previousBurnOnRead = burnOnRead
            let sentPriority = supportsPriority ? priority : PostPriority()
            let sentBurnOnRead = supportsBurnOnRead && burnOnRead
            sendRevision += 1
            let revision = sendRevision
            replaceText("", saveDraft: false)
            uploads = []
            priority = PostPriority()
            burnOnRead = false
            operation = { [weak self] in
                guard let self else { return }
                if !sentBurnOnRead || self.session.canSendBurnOnRead(channelId: self.target.channelId) {
                    let sent = await self.session.send(
                        postText,
                        channelId: self.target.channelId,
                        rootId: self.target.rootId,
                        fileIds: fileIds,
                        priority: sentPriority.isDefault ? nil : sentPriority,
                        burnOnRead: sentBurnOnRead
                    )
                    if sent {
                        if revision == self.sendRevision { self.updateDraft() }
                        return
                    }
                }
                let draft = self.editingPostId == nil ? self.text : self.draftBeforeEdit
                let occupied = !draft.isEmpty || self.editingPostId != nil || !self.uploads.isEmpty || !self.priority.isDefault
                if self.burnOnRead || (previousBurnOnRead && occupied)
                    || draft.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") {
                    self.deferredPosts.append(DeferredPost(
                        text: previousText, uploads: previousUploads, priority: previousPriority, burnOnRead: previousBurnOnRead
                    ))
                    return
                }
                self.burnOnRead = previousBurnOnRead
                let restored = [draft, previousText].filter { !$0.isEmpty }.joined(separator: "\n")
                if self.editingPostId == nil {
                    self.replaceText(restored)
                } else {
                    self.draftBeforeEdit = restored
                }
                self.uploads += previousUploads
                if self.priority.isDefault { self.priority = previousPriority }
            }
        }
        let previous = sendChain
        pendingSends += 1
        let task = Task { @MainActor [weak self] in
            await previous?.value
            await operation()
            self?.pendingSends -= 1
        }
        sendChain = task
        return task
    }

    func lastOwnPost() -> Post? {
        let posts = target.isThread ? session.threadPosts(rootId: target.rootId) : session.timelinePosts(channelId: target.channelId)
        func editable(_ post: Post) -> Bool {
            post.userId == session.myId && !post.isSystemMessage && !post.isDeleted && !session.isPending(postId: post.id)
        }
        return posts.last { editable($0) && (target.isThread || !$0.isReply) } ?? posts.last { editable($0) }
    }

    @discardableResult
    func editLastPost() -> Bool {
        guard let post = lastOwnPost() else { return false }
        beginEditing(post)
        return true
    }

    func beginEditing(_ post: Post) {
        guard !session.isPending(postId: post.id), !post.isDeleted else { return }
        if let failed = failedEdits.removeValue(forKey: post.id), failed.original == post.message {
            startEdit(postId: post.id, message: failed.draft)
        } else {
            startEdit(postId: post.id, message: post.message)
        }
    }

    func beginHistoryEdit(_ post: Post, message: String) -> Bool {
        guard account == session.client.cacheID, session.canViewEditHistory(of: post),
              post.channelId == target.channelId, !target.isThread || post.threadId == target.rootId,
              !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, post.message != message,
              editingPostId == nil, failedEdits[post.id] == nil, pendingSends == 0,
              !isPreviewing, !burnOnRead, !isExecutingCommand else { return false }
        startEdit(postId: post.id, message: message)
        return true
    }

    private func startEdit(postId: String, message: String) {
        if editingPostId == nil { draftBeforeEdit = text }
        editingPostId = postId
        replaceText(message)
        requestFocus()
    }

    func cancelEdit() {
        guard editingPostId != nil else { return }
        editingPostId = nil
        replaceText(draftBeforeEdit)
        draftBeforeEdit = ""
    }

    func accept(_ suggestion: AutocompleteSuggestion) {
        guard let query, suggestions.contains(suggestion) else { return }
        let result = AutocompleteParser.apply(suggestion, to: text, query: query)
        replaceText(result.text, cursor: result.cursor)
        clearSuggestions()
    }

    func clearSuggestions() {
        suggestionTask?.cancel()
        suggestionTask = nil
        matches = []
        commands = []
        commandRequest = nil
        completeWhenLoaded = false
        selectedIndex = 0
        query = nil
    }

    func refreshQuery() {
        if isSlashCommand {
            guard let next = CommandAutocomplete.query(in: text, cursor: cursor), let scope = commandScope else {
                clearSuggestions()
                return
            }
            refreshCommands(for: next, scope: scope)
            return
        }
        if commandRequest != nil { clearSuggestions() }
        let next = AutocompleteParser.query(in: text, cursor: cursor)
        guard next != query else { return }
        query = next
        suggestionTask?.cancel()
        guard let next else {
            matches = []
            selectedIndex = 0
            return
        }
        setSuggestions(localSuggestions(for: next))
        guard next.kind != .emoji else { return }
        let delay = debounce
        suggestionTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            let remote = await self.remoteSuggestions(for: next)
            guard !Task.isCancelled, self.query == next else { return }
            self.setSuggestions(Self.merge(self.suggestions, remote))
        }
    }

    private func refreshCommands(for next: AutocompleteQuery, scope: CommandScope) {
        if commandRequest == scope {
            if query != next { completeWhenLoaded = false }
            query = next
            setSuggestions(localSuggestions(for: next))
            return
        }
        clearSuggestions()
        query = next
        commandRequest = scope
        let delay = debounce
        suggestionTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            guard scope == self.commandScope else { return self.clearSuggestions() }
            let results = try? await self.session.client.commandCompletions(
                teamId: scope.teamId, channelId: self.target.channelId, rootId: self.target.rootId
            )
            guard !Task.isCancelled else { return }
            guard let results, scope == self.commandScope, let query = self.query, query.kind == .command else {
                self.clearSuggestions()
                return
            }
            self.suggestionTask = nil
            self.commands = CommandAutocomplete.suggestions(results)
            self.setSuggestions(self.localSuggestions(for: query))
            if self.completeWhenLoaded {
                self.completeWhenLoaded = false
                if let first = self.suggestions.first { self.accept(first) }
            }
        }
    }

    private func setSuggestions(_ list: [AutocompleteSuggestion]) {
        let previous = suggestions.indices.contains(selectedIndex) ? suggestions[selectedIndex].id : nil
        matches = query?.kind == .command ? list : Array(list.prefix(12))
        selectedIndex = previous.flatMap { id in suggestions.firstIndex { $0.id == id } } ?? 0
    }

    static func merge(_ first: [AutocompleteSuggestion], _ second: [AutocompleteSuggestion]) -> [AutocompleteSuggestion] {
        var seen = Set(first.map(\.id))
        var result = first
        for item in second where !seen.contains(item.id) {
            seen.insert(item.id)
            result.append(item)
        }
        return result
    }

    func localSuggestions(for query: AutocompleteQuery) -> [AutocompleteSuggestion] {
        let prefix = query.prefix.lowercased()
        switch query.kind {
        case .command:
            return commands.filter { $0.title.lowercased().hasPrefix("/" + prefix) }
        case .user:
            var result = session.users.values
                .filter { !$0.isDeactivated && Self.userMatches($0, prefix: prefix) }
                .sorted { $0.username < $1.username }
                .prefix(8)
                .map(userSuggestion)
            for (name, detail) in Self.specialMentions where name.hasPrefix(prefix) && !prefix.isEmpty {
                result.append(AutocompleteSuggestion(id: "special:\(name)", kind: .user, title: "@\(name)", subtitle: detail, replacement: "@\(name)"))
            }
            return result
        case .channel:
            return session.channels.values
                .filter { !$0.type.isDirectOrGroup && $0.teamId == session.currentTeamId && session.members[$0.id] != nil && !$0.isArchived }
                .filter { prefix.isEmpty || $0.name.lowercased().hasPrefix(prefix) || $0.displayName.lowercased().hasPrefix(prefix) }
                .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
                .prefix(8)
                .map(channelSuggestion)
        case .emoji:
            var result: [AutocompleteSuggestion] = Emoji.search(prefix, limit: 10).map {
                AutocompleteSuggestion(id: "emoji:\($0.name)", kind: .emoji, title: ":\($0.name):", subtitle: "", replacement: ":\($0.name):", glyph: $0.glyph)
            }
            for item in EmojiGlyph.frequent where item.name.hasPrefix(prefix) {
                result.append(AutocompleteSuggestion(id: "emoji:\(item.name)", kind: .emoji, title: ":\(item.name):", subtitle: "", replacement: ":\(item.name):", glyph: item.glyph))
            }
            for emoji in session.customEmojis.values.sorted(by: { $0.name < $1.name }) where emoji.name.hasPrefix(prefix) {
                result.append(AutocompleteSuggestion(id: "emoji:\(emoji.name)", kind: .emoji, title: ":\(emoji.name):", subtitle: "Custom", replacement: ":\(emoji.name):", customEmojiId: emoji.id))
            }
            return Self.merge([], result)
        }
    }

    func remoteSuggestions(for query: AutocompleteQuery) async -> [AutocompleteSuggestion] {
        switch query.kind {
        case .user:
            return await session.autocompleteUsers(query.prefix, channelId: target.channelId).filter { !$0.isDeactivated }.map(userSuggestion)
        case .channel:
            return await session.autocompleteChannels(query.prefix).filter { !$0.type.isDirectOrGroup && !$0.isArchived }.map(channelSuggestion)
        case .emoji, .command:
            return []
        }
    }

    static let specialMentions = [
        ("here", "Notifies everyone online in this channel"),
        ("channel", "Notifies everyone in this channel"),
        ("all", "Notifies everyone in this channel"),
    ]

    static func userMatches(_ user: User, prefix: String) -> Bool {
        guard !prefix.isEmpty else { return true }
        return user.username.lowercased().hasPrefix(prefix)
            || user.firstName.lowercased().hasPrefix(prefix)
            || user.lastName.lowercased().hasPrefix(prefix)
            || user.nickname.lowercased().hasPrefix(prefix)
    }

    func userSuggestion(_ user: User) -> AutocompleteSuggestion {
        let full = [user.fullName, user.nickname.isEmpty ? "" : "(\(user.nickname))"].filter { !$0.isEmpty }.joined(separator: " ")
        return AutocompleteSuggestion(id: "user:\(user.id)", kind: .user, title: "@\(user.username)", subtitle: full, replacement: "@\(user.username)", userId: user.id)
    }

    func channelSuggestion(_ channel: Channel) -> AutocompleteSuggestion {
        AutocompleteSuggestion(id: "channel:\(channel.id)", kind: .channel, title: channel.displayName.isEmpty ? channel.name : channel.displayName, subtitle: "~\(channel.name)", replacement: "~\(channel.name)")
    }

    var canAttach: Bool { !isPreviewing && editingPostId == nil && session.channels[target.channelId]?.isArchived != true }

    func attach(fileURLs: [URL]) {
        guard canAttach else { return }
        for url in fileURLs where url.isFileURL {
            guard let data = try? Data(contentsOf: url) else { continue }
            attach(data: data, filename: url.lastPathComponent)
        }
    }

    func attach(data: Data, filename: String, mimeType: String? = nil) {
        guard canAttach else { return }
        let upload = PendingUpload(filename: filename, size: Int64(data.count), state: .uploading)
        uploads.append(upload)
        let mime = mimeType ?? MimeType.of(filename: filename)
        Task { [weak self] in
            guard let self else { return }
            let info = await self.session.upload(channelId: self.target.channelId, filename: filename, data: data, mimeType: mime)
            guard let index = self.uploads.firstIndex(where: { $0.id == upload.id }) else { return }
            self.uploads[index].state = info.map { .uploaded($0) } ?? .failed
        }
    }

    func insert(_ string: String) {
        let ns = text as NSString
        let location = min(cursor, ns.length)
        let updated = ns.replacingCharacters(in: NSRange(location: location, length: 0), with: string)
        replaceText(updated, cursor: location + (string as NSString).length)
        requestFocus()
    }

    func format(_ format: ComposerFormat) {
        guard !isPreviewing else { return }
        onFormat?(format)
    }

    func removeUpload(_ id: UUID) {
        uploads.removeAll { $0.id == id }
    }
}
