import AppKit
import BoltunKit
import BoltunMarkup
import SwiftUI

struct TimelineEntryView: View {
    let layout: TimelineLayout
    let entry: TimelineLayout.Entry
    let workspace: Workspace
    var inThread = false
    var highlightedPostId: String?
    var onFrame: ((String, CGRect?) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TimelineItemView(
                item: layout.item(for: entry),
                workspace: workspace,
                inThread: inThread,
                highlightedPostId: highlightedPostId,
                onFrame: onFrame
            )
            .background {
                let nearby = layout.nearbyPosts(for: entry)
                if !nearby.isEmpty {
                    Color.clear.task(id: entry.id, priority: .utility) {
                        await workspace.renderCache.prepare(nearby, context: workspace.markupContext())
                    }
                }
            }
        }
    }
}

struct TimelineItemView: View {
    let item: TimelineItem
    let workspace: Workspace
    var inThread = false
    var highlightedPostId: String?
    var onFrame: ((String, CGRect?) -> Void)?

    var body: some View {
        if let onFrame {
            content
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { [id = item.id] in onFrame(id, $0) }
                .onDisappear { [id = item.id] in onFrame(id, nil) }
        } else {
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        switch item {
        case .date(let title):
            DateSeparator(title: title)
        case .newMessages:
            NewMessagesLine()
        case .replies(let count):
            HStack(spacing: 10) {
                Text(count == 1 ? "1 reply" : "\(count) replies")
                    .scaledFont(11.5, weight: .semibold)
                    .foregroundStyle(Theme.textSecondary)
                Rectangle().fill(Theme.separator).frame(height: 1)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        case .post(let model):
            MessageRow(model: model, workspace: workspace, inThread: inThread, highlighted: model.id == highlightedPostId)
                .equatable()
        }
    }
}

struct DateSeparator: View {
    let title: String

    var body: some View {
        HStack(spacing: 12) {
            Rectangle().fill(Theme.separator).frame(height: 1)
            Text(title)
                .scaledFont(11.5, weight: .semibold)
                .foregroundStyle(Theme.textPrimary.opacity(0.8))
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(Capsule().fill(Theme.content))
                .overlay(Capsule().strokeBorder(Theme.separator))
            Rectangle().fill(Theme.separator).frame(height: 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

struct NewMessagesLine: View {
    var body: some View {
        HStack(spacing: 8) {
            Rectangle().fill(Theme.newMessages).frame(height: 1)
            Text("New Messages")
                .scaledFont(11, weight: .bold)
                .foregroundStyle(Theme.newMessages)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }
}

struct MessageRow: View, Equatable {
    @Environment(\.interfaceScale) private var scale
    let model: MessageRowModel
    let workspace: Workspace
    var inThread = false
    var highlighted = false
    @Environment(ScrollActivity.self) private var activity: ScrollActivity?
    @State private var pointerInside: Bool
    var hovering: Bool { pointerInside && activity?.allowsHover != false }
    @State private var pickerShown = false
    @State private var allReactionsShown = false
    @State private var acknowledgementsShown = false
    @State private var choosingReminder = false
    @State private var reminderConfirmation: Date?
    @State private var allReactionsTab = ReactionTab.all
    @State private var editHistory: EditHistoryTarget?
    @State private var pinnedPostsShown = false

    init(model: MessageRowModel, workspace: Workspace, inThread: Bool = false, highlighted: Bool = false, hovering: Bool = false) {
        self.model = model
        self.workspace = workspace
        self.inThread = inThread
        self.highlighted = highlighted
        _pointerInside = State(initialValue: hovering)
    }

    nonisolated static func == (lhs: MessageRow, rhs: MessageRow) -> Bool {
        MainActor.assumeIsolated {
            lhs.model == rhs.model && lhs.inThread == rhs.inThread && lhs.highlighted == rhs.highlighted && lhs.workspace === rhs.workspace
        }
    }

    var post: Post { model.post }

    var showsAttachments: Bool {
        !post.isDeleted && !post.isBurnOnReadConcealed(for: workspace.session.myId)
    }

    var body: some View {
        HStack(alignment: .top, spacing: scale.size(10)) {
            gutter
            VStack(alignment: .leading, spacing: 3) {
                if !post.isDeleted && (post.isPinned || showsSaved) { markers }
                if !model.isContinuation { header }
                if let reply = model.replyContext { ReplyIndicator(context: reply) { open(thread: reply.rootId) } }
                if let burn = model.burnOnRead, burn.showsPlaceholder {
                    BurnOnReadPlaceholder(model: burn) { Task { await workspace.revealBurnOnRead(postId: burn.postId) } }
                } else {
                    content
                }
                if showsAttachments {
                    if !post.attachments.isEmpty { AttachmentsView(attachments: post.attachments) }
                    if !post.metadata.files.isEmpty {
                        FilesView(files: post.metadata.files, workspace: workspace, allowsQuickLook: !post.isBurnOnRead)
                    }
                }
                if !post.isDeleted {
                    if let acknowledgement = model.acknowledgement {
                        AcknowledgementButton(model: acknowledgement, onShowPeople: { acknowledgementsShown = true }) {
                            Task { await workspace.toggleAcknowledgement(postId: acknowledgement.postId) }
                        }
                        .modifier(PostPeoplePopover(workspace: workspace, anchor: acknowledgementProfileAnchor, showingList: $acknowledgementsShown) {
                            AcknowledgementPopover(model: acknowledgement, client: workspace.session.client, onSelect: showAcknowledgementProfile)
                        })
                    }
                    if let date = reminderConfirmation {
                        let time = TimeFormatting.format(date, "MMM d, yyyy 'at' h:mm a z", calendar: workspace.reminderCalendar)
                        Label("Reminder set for \(time)", systemImage: "clock.badge.checkmark")
                            .scaledFont(11.5, weight: .medium)
                            .foregroundStyle(Theme.link)
                            .task(id: date) {
                                try? await Task.sleep(for: .seconds(5))
                                if !Task.isCancelled { reminderConfirmation = nil }
                            }
                    }
                    if !model.reactions.isEmpty { reactions }
                    if !inThread {
                        if let thread = model.thread {
                            ThreadSummaryButton(
                                summary: thread, client: workspace.session.client, following: model.following,
                                onToggleFollow: toggleFollow, onSelectParticipant: showParticipantProfile
                            ) {
                                open(thread: post.id)
                            }
                            .background { MentionPopoverAnchor(workspace: workspace, anchor: participantProfileAnchor) }
                        } else if model.replyCount > 0 {
                            replyButton
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if model.isContinuation, let readStatus = model.readStatus {
                ReadStatusIndicator(model: readStatus).padding(.top, 4)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 20)
        .padding(.top, model.isContinuation ? 2 : scale.size(8))
        .padding(.bottom, 2)
        .background(background.animation(.easeOut(duration: 0.35), value: highlighted))
        .overlay(alignment: .leading) {
            if model.mentionsMe { Rectangle().fill(Theme.mentionRowBar).frame(width: 2) }
        }
        .overlay(alignment: .topTrailing) {
            if (hovering || pickerShown) && !post.isDeleted && !model.isSystem {
                actionBar.offset(x: -16, y: model.isContinuation ? -14 : -8)
            }
        }
        .onHover { pointerInside = $0 }
        .contextMenu { menuItems }
        .sheet(isPresented: $choosingReminder) {
            PostReminderPicker(workspace: workspace, onConfirm: scheduleReminder)
        }
    }

    var background: Color {
        if highlighted { return Theme.postHighlight }
        if model.mentionsMe { return hovering ? Theme.mentionRowHover : Theme.mentionRow }
        return hovering ? Theme.hover : .clear
    }

    @ViewBuilder var gutter: some View {
        if model.isSystem && !model.isContinuation {
            Image(systemName: "info.circle")
                .scaledFont(18)
                .foregroundStyle(Theme.textSecondary)
                .frame(width: scale.size(36), height: scale.size(22))
        } else if model.isContinuation {
            timestamp
                .scaledFont(10)
                .fixedSize()
                .frame(width: scale.size(36), alignment: .trailing)
                .padding(.top, 3)
                .opacity(hovering ? 1 : 0)
        } else {
            profileTrigger(.avatar) {
                Avatar(url: model.avatarURL, client: workspace.session.client, name: model.authorName, size: scale.size(36), status: model.authorStatus, statusRing: Theme.content)
            }
        }
    }

    var profileSurface: ProfileAnchor.Surface { inThread ? .thread : .channel }

    @ViewBuilder
    func profileTrigger<Label: View>(_ kind: ProfileAnchor.Kind, @ViewBuilder label: @escaping () -> Label) -> some View {
        if !model.isSystem, let request = workspace.profileRequest(for: post) {
            ProfilePopoverTrigger(workspace: workspace, anchor: ProfileAnchor(surface: profileSurface, kind: kind, id: post.id), request: request, label: label)
        } else {
            label()
        }
    }

    var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            profileTrigger(.name) {
                Text(model.isSystem ? "System" : model.authorName)
                    .scaledFont(13.5, weight: .semibold)
                    .foregroundStyle(Theme.textPrimary)
            }
            if post.overrideUsername != nil || post.props["from_bot"]?.boolValue == true {
                Text("BOT")
                    .scaledFont(9, weight: .bold)
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.1)))
            }
            timestamp.scaledFont(11.5)
            if let readStatus = model.readStatus { ReadStatusIndicator(model: readStatus) }
            PostPriorityBadge(level: model.priority)
            if let burn = model.burnOnRead {
                if burn.showsTimer {
                    BurnOnReadTimerChip(model: burn, now: workspace.now) { workspace.pendingBurn = post }
                } else if burn.showsBadge {
                    BurnOnReadBadge(model: burn) { workspace.burnOnReadActivated(burn) }
                }
            }
        }
    }

    var canOpenTimestamp: Bool {
        !post.id.isEmpty && !post.isDeleted && post.pendingPostId != post.id && !workspace.session.isPending(postId: post.id)
    }

    func openTimestamp() async {
        guard canOpenTimestamp else { return }
        await workspace.jump(to: post)
    }

    var timestamp: some View {
        let text = model.isContinuation
            ? model.timeText.replacingOccurrences(of: " AM", with: "").replacingOccurrences(of: " PM", with: "")
            : model.timeText
        return Group {
            if canOpenTimestamp {
                Button(text) { Task { await openTimestamp() } }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .accessibilityLabel("Jump to message at \(model.fullTimeText)")
                    .help("\(model.fullTimeText) · Jump to message")
            } else {
                Text(text).help(model.fullTimeText)
            }
        }
        .lineLimit(1)
        .foregroundStyle(Theme.textSecondary)
    }

    var showsSaved: Bool {
        workspace.session.savedPostIds.contains(post.id) && workspace.session.canSavePost(post)
    }

    func openSaved() {
        guard showsSaved, workspace.rightPane != .savedPosts else { return }
        workspace.toggleSavedPosts()
    }

    func preparePinnedPosts() async -> Bool {
        guard post.isPinned, !post.isDeleted else { return false }
        if workspace.session.currentChannelId != post.channelId {
            await workspace.select(channelId: post.channelId)
        }
        return !Task.isCancelled && workspace.session.currentChannelId == post.channelId
    }

    var markers: some View {
        HStack(spacing: 10) {
            if post.isPinned {
                Button {
                    Task { pinnedPostsShown = await preparePinnedPosts() }
                } label: {
                    Label("Pinned", systemImage: "pin.fill").foregroundStyle(Theme.away)
                }
                .help("Open pinned messages")
                .onChange(of: workspace.session.currentChannelId) { _, id in
                    if id != post.channelId { pinnedPostsShown = false }
                }
                .popover(isPresented: $pinnedPostsShown, arrowEdge: .bottom) {
                    PinnedPostsPopover(workspace: workspace, channelId: post.channelId) { pinnedPostsShown = false }
                        .id(workspace.session.client.cacheID)
                }
            }
            if showsSaved {
                Button(action: openSaved) {
                    Label("Saved", systemImage: "bookmark.fill").foregroundStyle(Theme.link)
                }
                .help("Open saved messages")
            }
        }
        .buttonStyle(.plain)
        .labelStyle(.titleAndIcon)
        .scaledFont(10.5, weight: .medium)
        .pointerStyle(.link)
    }

    @ViewBuilder var content: some View {
        if post.isDeleted {
            Text("(message deleted)")
                .font(Theme.messageFont(scale: scale.text).italic())
                .foregroundStyle(Theme.textSecondary)
        } else if model.isSystem {
            Text(MessageRenderer.plainText(post.message))
                .font(Theme.messageFont(scale: scale.text))
                .foregroundStyle(Theme.textSecondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        } else if !model.blocks.isEmpty || post.isEdited {
            VStack(alignment: .leading, spacing: 2) {
                let body = MessageBody(blocks: model.blocks, client: workspace.session.client)
                if model.needsMentionTracking {
                    body.mentionProfiles(workspace: workspace, anchor: ProfileAnchor(surface: profileSurface, kind: .mention, id: post.id), channelId: post.channelId)
                } else {
                    body
                }
                if post.isEdited {
                    let timestamp = TimeFormatting.full(post.editAt.mattermostDate, calendar: workspace.calendar)
                    if workspace.session.canViewEditHistory(of: post) {
                        Button("Edited") { editHistory = EditHistoryTarget(id: post.id, account: workspace.session.client.cacheID, inThread: inThread) }
                            .buttonStyle(.plain)
                            .scaledFont(10.5)
                            .foregroundStyle(Theme.link)
                            .help("Edited \(timestamp) · View edit history")
                            .sheet(item: $editHistory) { target in
                                EditHistorySheet(workspace: workspace, target: target)
                            }
                    } else {
                        Text("Edited").scaledFont(10.5).foregroundStyle(Theme.textSecondary).help("Edited \(timestamp)")
                    }
                }
            }
        }
    }

    var reactions: some View {
        FlowLayout(spacing: 4) {
            ForEach(model.reactions) { reaction in
                ReactionChip(
                    reaction: reaction,
                    client: workspace.session.client,
                    onSelectPerson: showReactorProfile,
                    onViewAll: { showAllReactions(.emoji(reaction.emojiName)) }
                ) {
                    Task { await workspace.toggleReaction(postId: post.id, emojiName: reaction.emojiName) }
                }
            }
            Button { pickerShown = true } label: {
                Image(systemName: "face.smiling")
                    .scaledFont(12)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: scale.size(30), height: scale.size(22))
                    .background(Capsule().fill(Theme.reactionBackground))
            }
            .buttonStyle(.plain)
            .help("Add reaction")
        }
        .modifier(PostPeoplePopover(workspace: workspace, anchor: reactionProfileAnchor, showingList: $allReactionsShown) {
            AllReactionsView(reactions: model.reactions, client: workspace.session.client, selection: allReactionsTab, onSelect: showReactorProfile)
        })
        .padding(.top, 3)
    }

    var reactionProfileAnchor: ProfileAnchor {
        ProfileAnchor(surface: profileSurface, kind: .reaction, id: post.id)
    }

    var acknowledgementProfileAnchor: ProfileAnchor {
        ProfileAnchor(surface: profileSurface, kind: .acknowledgement, id: post.id)
    }

    var participantProfileAnchor: ProfileAnchor {
        ProfileAnchor(surface: profileSurface, kind: .participant, id: post.id)
    }

    func showParticipantProfile(_ participant: ThreadParticipant) {
        workspace.showProfile(ProfilePopoverRequest(userId: participant.id, channelId: post.channelId), anchor: participantProfileAnchor)
    }

    func showAcknowledgementProfile(_ person: AcknowledgementPerson) {
        acknowledgementsShown = false
        workspace.showProfile(ProfilePopoverRequest(userId: person.id, channelId: post.channelId), anchor: acknowledgementProfileAnchor)
    }

    func showReactorProfile(_ person: ReactionPerson) {
        allReactionsShown = false
        workspace.showProfile(ProfilePopoverRequest(userId: person.id, channelId: post.channelId), anchor: reactionProfileAnchor)
    }

    func showAllReactions(_ tab: ReactionTab) {
        allReactionsTab = tab
        allReactionsShown = true
    }

    var replyButton: some View {
        HoverLinkButton(action: { open(thread: post.id) }) {
            HStack(spacing: 4) {
                Image(systemName: "arrowshape.turn.up.left.2")
                Text(model.replyCount == 1 ? "1 reply" : "\(model.replyCount) replies")
            }
            .scaledFont(12, weight: .semibold)
            .foregroundStyle(Theme.link)
        }
        .help("Open thread")
        .padding(.top, 2)
    }

    var actionBar: some View {
        HStack(spacing: 0) {
            IconButton(systemName: "face.smiling", help: "Add reaction") { pickerShown = true }
                .popover(isPresented: $pickerShown, arrowEdge: .bottom) {
                    EmojiPicker(workspace: workspace) { name in
                        pickerShown = false
                        Task { await workspace.toggleReaction(postId: post.id, emojiName: name) }
                    }
                }
            if workspace.session.canSavePost(post) {
                SavePostButton(session: workspace.session, postId: post.id)
            }
            if !inThread || !post.isReply {
                IconButton(systemName: "arrowshape.turn.up.left", help: "Reply") { Task { await workspace.reply(to: post) } }
            }
            Menu {
                menuItems
            } label: {
                Image(systemName: "ellipsis")
                    .scaledFont(13, weight: .medium)
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 28, height: 28)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 28, height: 28)
            .help("More actions")
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7).fill(Theme.popover))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.border))
        .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
    }

    @ViewBuilder var menuItems: some View {
        if workspace.canQuote(post, inThread: inThread) {
            Button("Quote") { workspace.quote(post, inThread: inThread) }
        }
        Button("Reply") { Task { await workspace.reply(to: post) } }
        if workspace.session.canMarkUnread(post) {
            Button("Mark as Unread") { Task { await workspace.session.markUnread(postId: post.id) } }
        }
        if model.isMine && !model.isSystem {
            Button("Edit") { workspace.beginEdit(post) }
            if workspace.session.canViewEditHistory(of: post) {
                Button("View Edit History") { editHistory = EditHistoryTarget(id: post.id, account: workspace.session.client.cacheID, inThread: inThread) }
            }
        }
        if workspace.session.canSavePost(post) {
            let saved = workspace.session.savedPostIds.contains(post.id)
            Button(saved ? "Remove from Saved" : "Save for Later") {
                Task { await workspace.session.setSaved(postId: post.id, saved: !saved) }
            }
            .disabled(workspace.session.isSavingPost(post.id))
        }
        if workspace.session.canForwardPost(post) {
            Button("Forward…") {
                workspace.forwardMessage = ForwardMessage(session: workspace.session, postId: post.id)
            }
        }
        Button("Copy Text") { workspace.copyText(post) }
        Button("Copy Link") { workspace.copyLink(post) }
        if !post.isDeleted && !workspace.session.isPending(postId: post.id) {
            Button(post.isPinned ? "Unpin from Channel" : "Pin to Channel") { Task { await workspace.togglePin(post) } }
                .disabled(workspace.session.pendingPins.contains(post.id))
        }
        if let following = model.following {
            Button(following ? "Unfollow Thread" : "Follow Thread", action: toggleFollow)
        }
        if workspace.session.canSetReminder(for: post) {
            Menu("Remind Me About This") {
                ForEach(ReminderPreset.allCases, id: \.self) { preset in
                    Button(preset.rawValue) {
                        if let date = preset.date(from: workspace.now(), calendar: workspace.reminderCalendar) {
                            scheduleReminder(date)
                        }
                    }
                }
                Divider()
                Button("Custom…") { choosingReminder = true }
            }
            .disabled(workspace.session.pendingReminderPostIds.contains(post.id))
        }
        if !model.reactions.isEmpty && !post.isDeleted {
            Button(ReactionText.viewAllTitle) { showAllReactions(.all) }
        }
        if model.isMine {
            Divider()
            Button("Delete", role: .destructive) { workspace.requestDelete(post) }
        }
    }

    func scheduleReminder(_ date: Date) {
        Task {
            if await workspace.session.setReminder(postId: post.id, at: date) { reminderConfirmation = date }
        }
    }

    func open(thread rootId: String) {
        Task { await workspace.openThread(rootId: rootId) }
    }

    func toggleFollow() {
        guard let following = model.following else { return }
        Task { await workspace.setFollowing(threadId: post.id, !following) }
    }
}

struct PostPeoplePopover<People: View>: ViewModifier {
    let workspace: Workspace
    let anchor: ProfileAnchor
    @Binding var showingList: Bool
    @ViewBuilder let people: () -> People

    var isPresented: Binding<Bool> {
        let profile = workspace.profileBinding(for: anchor)
        return Binding(
            get: { showingList || profile.wrappedValue },
            set: { shown in
                guard !shown else { return }
                showingList = false
                profile.wrappedValue = false
            }
        )
    }

    func body(content: Content) -> some View {
        content.popover(isPresented: isPresented, arrowEdge: .top) {
            if let presentation = workspace.profilePopover, presentation.anchor == anchor {
                ProfilePopoverView(workspace: workspace, request: presentation.request)
            } else {
                people()
            }
        }
    }
}

struct ThreadSummaryButton: View {
    @Environment(\.interfaceScale) private var scale
    let summary: ThreadSummary
    let client: APIClient?
    var following: Bool?
    var onToggleFollow: () -> Void = {}
    let onSelectParticipant: (ThreadParticipant) -> Void
    let action: () -> Void
    @State private var hovering: Bool

    init(summary: ThreadSummary, client: APIClient?, following: Bool? = nil, onToggleFollow: @escaping () -> Void = {}, onSelectParticipant: @escaping (ThreadParticipant) -> Void, hovering: Bool = false, action: @escaping () -> Void) {
        self.summary = summary
        self.client = client
        self.following = following
        self.onToggleFollow = onToggleFollow
        self.onSelectParticipant = onSelectParticipant
        self.action = action
        _hovering = State(initialValue: hovering)
    }

    var body: some View {
        HStack(spacing: 10) {
            if !summary.participants.isEmpty { participants }
            Button(action: action) {
                HStack(spacing: 4) {
                    Text(summary.replyText)
                        .lineLimit(1)
                        .layoutPriority(1)
                        .scaledFont(12.5, weight: .semibold)
                        .foregroundStyle(Theme.link)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? Theme.linkHover : .clear))
                    if !summary.lastReplyText.isEmpty {
                        ViewThatFits(in: .horizontal) {
                            Text(summary.lastReplyText)
                                .scaledFont(11.5)
                                .foregroundStyle(Theme.textSecondary)
                            Color.clear.frame(width: 0, height: 0)
                        }
                    }
                    if summary.hasNewReplies {
                        Circle().fill(Theme.link).frame(width: 7, height: 7).padding(.leading, 2).help("New replies")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .pointerStyle(.link)
            .onHover { hovering = $0 }
            .help("Open thread")
            .layoutPriority(1)
            if let following {
                ThreadFollowButton(following: following, action: onToggleFollow)
            }
        }
        .padding(.top, 2)
    }

    var participants: some View {
        HStack(spacing: -6) {
            ForEach(summary.participants) { participant in
                Button { onSelectParticipant(participant) } label: {
                    Avatar(url: participant.avatarURL, client: client, name: participant.name, size: scale.size(20))
                        .overlay(Circle().strokeBorder(Theme.content, lineWidth: 1.5))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help(ReactionText.viewProfile(participant.name))
                .accessibilityLabel(ReactionText.viewProfile(participant.name))
            }
        }
    }
}

struct ThreadFollowButton: View {
    let following: Bool
    let action: () -> Void
    @State private var hovering: Bool

    init(following: Bool, hovering: Bool = false, action: @escaping () -> Void) {
        self.following = following
        self.action = action
        _hovering = State(initialValue: hovering)
    }

    var title: String {
        guard following else { return "Follow" }
        return hovering ? "Unfollow" : "Following"
    }

    var body: some View {
        Button(action: action) {
            let bell = Image(systemName: following ? (hovering ? "bell.slash" : "bell.fill") : "bell")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) {
                    bell
                    Text(title)
                }
                bell
            }
            .scaledFont(11.5, weight: .semibold)
            .foregroundStyle(following && !hovering ? Theme.link : (hovering ? Theme.textPrimary : Theme.textSecondary))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(hovering ? Color.white.opacity(0.08) : .clear))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .pointerStyle(.link)
        .onHover { hovering = $0 }
        .help(following ? "Stop following this thread" : "Follow this thread to get notified about new replies")
        .accessibilityLabel(following ? "Unfollow thread" : "Follow thread")
    }
}

struct HoverLinkButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label()
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? Theme.linkHover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .pointerStyle(.link)
        .onHover { hovering = $0 }
        .padding(.leading, -5)
    }
}

struct ReplyIndicator: View {
    let context: ReplyContext
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "arrowshape.turn.up.left.fill").scaledFont(9)
                Group {
                    if context.authorName.isEmpty {
                        Text("Replied in thread")
                    } else {
                        Text("Replied to \(context.authorName): ").fontWeight(.semibold) + Text(context.snippet)
                    }
                }
                .lineLimit(1)
                .truncationMode(.tail)
            }
            .scaledFont(12)
            .foregroundStyle(Theme.textSecondary)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help("Open thread")
    }
}

struct EmojiGlyphView: View {
    let name: String
    let glyph: String?
    let customEmojiId: String?
    let client: APIClient?
    var size: CGFloat = 16

    var body: some View {
        if let glyph {
            Text(glyph).font(.system(size: size))
        } else if let customEmojiId, let client {
            RemoteImage(url: client.customEmojiImageURL(id: customEmojiId), client: client, maxPixel: 64, contentMode: .fit) {
                Text(":\(name):").font(.system(size: size * 0.7))
            }
            .frame(width: size + 2, height: size + 2)
        } else {
            Text(":\(name):")
                .font(.system(size: size * 0.72, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
        }
    }
}

struct AttachmentsView: View {
    let attachments: [JSONValue]
    @Environment(\.interfaceScale.text) private var fontScale

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(attachments.enumerated()), id: \.offset) { _, attachment in
                let summary = AttachmentSummary(attachment)
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 1.5).fill(summary.color).frame(width: 3)
                    VStack(alignment: .leading, spacing: 3) {
                        if !summary.pretext.isEmpty { Text(AttachmentSummary.linkedText(summary.pretext)).foregroundStyle(Theme.textSecondary) }
                        if !summary.author.isEmpty { label(summary.author, url: summary.authorURL) }
                        if !summary.title.isEmpty { label(summary.title, url: summary.titleURL).fontWeight(.semibold) }
                        if !summary.text.isEmpty { Text(AttachmentSummary.linkedText(summary.text)) }
                        ForEach(Array(summary.fields.enumerated()), id: \.offset) { _, field in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(field.0).scaledFont(12, weight: .semibold)
                                Text(AttachmentSummary.linkedText(field.1)).foregroundStyle(Theme.textPrimary.opacity(0.9))
                            }
                        }
                    }
                    .font(Theme.messageFont(scale: fontScale))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.03)))
            }
        }
    }

    @ViewBuilder
    private func label(_ text: String, url: URL?) -> some View {
        if let url {
            Link(text, destination: url)
                .foregroundStyle(Theme.link)
                .help(url.absoluteString)
        } else {
            Text(text)
        }
    }
}

struct AttachmentSummary {
    var pretext: String
    var author: String
    var authorURL: URL?
    var title: String
    var titleURL: URL?
    var text: String
    var fields: [(String, String)]
    var color: Color

    init(_ value: JSONValue) {
        pretext = value["pretext"]?.stringValue ?? ""
        author = value["author_name"]?.stringValue ?? ""
        authorURL = Self.webURL(value["author_link"]?.stringValue)
        title = value["title"]?.stringValue ?? ""
        titleURL = Self.webURL(value["title_link"]?.stringValue)
        let body = value["text"]?.stringValue ?? ""
        text = body.isEmpty ? (title.isEmpty && pretext.isEmpty ? (value["fallback"]?.stringValue ?? "") : "") : body
        fields = (value["fields"]?.arrayValue ?? []).compactMap { field in
            guard let title = field["title"]?.stringValue else { return nil }
            return (title, field["value"]?.stringValue ?? "")
        }
        color = Self.color(hex: value["color"]?.stringValue) ?? Theme.quoteBar
    }

    static func webURL(_ raw: String?) -> URL? {
        guard let raw, let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.user == nil, url.password == nil, DeepLink(url: url)?.isWeb == true else { return nil }
        return url
    }

    static func linkedText(_ text: String) -> AttributedString {
        guard text.contains("://") else { return AttributedString(text) }
        var result = AttributedString()
        for block in MessageRenderer.cached(text) {
            guard case .paragraph(var line) = block else { return AttributedString(text) }
            let blocked = line.runs.compactMap { run -> Range<AttributedString.Index>? in
                guard let url = run.link, webURL(url.absoluteString) == nil else { return nil }
                return run.range
            }
            for range in blocked { line[range].link = nil }
            if !result.characters.isEmpty { result.append(AttributedString("\n\n")) }
            result.append(line)
        }
        return result
    }

    static func color(hex: String?) -> Color? {
        guard var hex, !hex.isEmpty else { return nil }
        switch hex {
        case "good": return Theme.online
        case "warning": return Theme.away
        case "danger": return Theme.dnd
        default: break
        }
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        return Color(red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255, blue: Double(value & 0xff) / 255)
    }
}

struct FilesView: View {
    let files: [FileInfo]
    let workspace: Workspace
    var allowsQuickLook = true

    var body: some View {
        let images = ImageGallery.images(files)
        let others = files.filter { !$0.isImage || $0.kind == .svg }
        VStack(alignment: .leading, spacing: 6) {
            if !images.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(images) { file in
                        ImageThumbnail(file: file, client: workspace.session.client) { workspace.previewImage(file, in: images) }
                    }
                }
            }
            ForEach(others) { file in
                FileChip(file: file, workspace: workspace, allowsQuickLook: allowsQuickLook)
            }
        }
        .padding(.top, 3)
    }
}

enum ThumbnailSizing {
    static func size(width: Int, height: Int, maxWidth: CGFloat = 340, maxHeight: CGFloat = 240) -> CGSize {
        guard width > 0, height > 0 else { return CGSize(width: 200, height: 140) }
        let scale = min(1, maxWidth / CGFloat(width), maxHeight / CGFloat(height))
        return CGSize(width: max(48, CGFloat(width) * scale), height: max(36, CGFloat(height) * scale))
    }
}

struct ImageThumbnail: View {
    static let maxPixel: CGFloat = 700

    let file: FileInfo
    let client: APIClient
    let action: () -> Void

    static func url(for file: FileInfo, client: APIClient) -> URL {
        file.hasPreviewImage ? client.filePreviewURL(id: file.id) : client.fileURL(id: file.id)
    }

    var body: some View {
        let size = ThumbnailSizing.size(width: file.width, height: file.height)
        Button(action: action) {
            RemoteImage(url: Self.url(for: file, client: client), client: client, maxPixel: Self.maxPixel, contentMode: .fill) {
                ZStack {
                    Theme.codeBackground
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.separator))
        }
        .buttonStyle(.plain)
        .help(file.name)
    }
}

struct FileChip: View {
    let file: FileInfo
    let workspace: Workspace
    var allowsQuickLook = true

    static func icon(for file: FileInfo) -> String {
        let ext = file.extension.lowercased()
        if ["zip", "gz", "tar", "rar", "7z"].contains(ext) { return "doc.zipper" }
        if ["mp4", "mov", "avi", "mkv", "webm"].contains(ext) { return "film" }
        if ["mp3", "wav", "m4a", "ogg", "flac"].contains(ext) { return "waveform" }
        if ["pdf"].contains(ext) { return "doc.richtext" }
        if ["swift", "js", "ts", "py", "go", "rs", "c", "h", "json", "yaml", "yml", "sh"].contains(ext) { return "chevron.left.forwardslash.chevron.right" }
        return "doc"
    }

    func preview() async {
        guard allowsQuickLook else { return }
        await workspace.previewChannelFile(file)
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                Task { await preview() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: Self.icon(for: file))
                        .scaledFont(20)
                        .foregroundStyle(Theme.accent)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(file.name)
                            .scaledFont(12.5, weight: .semibold)
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text([file.extension.uppercased(), FileSizeText.text(file.size)].filter { !$0.isEmpty }.joined(separator: " · "))
                            .scaledFont(11)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .disabled(!allowsQuickLook || workspace.preparingPreviews.contains(file.id))
            .help(allowsQuickLook ? "Preview \(file.name)" : file.name)
            .accessibilityLabel(allowsQuickLook ? "Preview \(file.name)" : file.name)
            if workspace.preparingPreviews.contains(file.id) || workspace.downloading.contains(file.id) {
                ProgressView().controlSize(.small)
            }
            IconButton(systemName: "arrow.down.circle", help: "Download \(file.name)") {
                Task { await workspace.download(file) }
            }
            .accessibilityLabel("Download \(file.name)")
            .disabled(workspace.downloading.contains(file.id))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: 300)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.border))
    }
}

struct EmojiPicker: View {
    let workspace: Workspace
    let onPick: (String) -> Void
    @State private var query = ""

    var body: some View {
        let choices = workspace.emojiChoices(query: query)
        VStack(spacing: 8) {
            TextField("Search emoji", text: $query)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 4), count: 8), spacing: 4) {
                    ForEach(choices, id: \.name) { choice in
                        Button { onPick(choice.name) } label: {
                            Text(choice.glyph).scaledFont(21).frame(width: 32, height: 32)
                        }
                        .buttonStyle(.plain)
                        .help(":\(choice.name):")
                    }
                }
            }
            .frame(height: 200)
            if choices.isEmpty {
                Text("No emoji found").scaledFont(12).foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(10)
        .frame(width: 300)
    }
}
