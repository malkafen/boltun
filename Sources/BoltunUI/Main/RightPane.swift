import BoltunKit
import BoltunMarkup
import SwiftUI

struct RightPaneView: View {
    let workspace: Workspace

    var body: some View {
        Group {
            switch workspace.rightPane {
            case .thread(let rootId): ThreadPane(workspace: workspace, rootId: rootId).id(rootId)
            case .search: SearchPane(workspace: workspace)
            case .savedPosts: SavedPostsPane(workspace: workspace)
            case .members: ChannelMembersPane(workspace: workspace)
            case .channelFiles(let channelId): ChannelFilesPane(workspace: workspace, channelId: channelId)
            case nil: EmptyView()
            }
        }
        .background(Theme.content)
    }
}

struct PaneHeader<Accessory: View>: View {
    @Environment(\.interfaceScale) private var scale
    let title: String
    var subtitle: String = ""
    let accessory: Accessory
    let onClose: () -> Void

    init(title: String, subtitle: String = "", onClose: @escaping () -> Void, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.subtitle = subtitle
        self.onClose = onClose
        self.accessory = accessory()
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title).scaledFont(15, weight: .bold).foregroundStyle(Theme.textPrimary).lineLimit(1).layoutPriority(1)
            if !subtitle.isEmpty {
                Text(subtitle).scaledFont(12).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            accessory.layoutPriority(1)
            IconButton(systemName: "xmark", help: "Close", action: onClose)
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(minHeight: scale.size(56))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.separator).frame(height: 1) }
    }
}

extension PaneHeader where Accessory == EmptyView {
    init(title: String, subtitle: String = "", onClose: @escaping () -> Void) {
        self.init(title: title, subtitle: subtitle, onClose: onClose) { EmptyView() }
    }
}

struct ThreadPane: View {
    @State private var activity = ScrollActivity()
    let workspace: Workspace
    let rootId: String

    var body: some View {
        let session = workspace.session
        let layout = workspace.threadLayout(rootId: rootId)
        let items = layout.entries
        let root = session.posts[rootId]
        let channelName = root.flatMap { session.channels[$0.channelId] }.map { session.displayName(channel: $0) } ?? ""
        VStack(spacing: 0) {
            PaneHeader(title: "Thread", subtitle: channelName, onClose: { workspace.closeRightPane() }) {
                if let following = workspace.threadFollowing {
                    ThreadFollowButton(following: following) {
                        Task { await workspace.setFollowing(threadId: rootId, !following) }
                    }
                }
            }
            if items.isEmpty && session.threads[rootId]?.isLoading == true {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if root == nil && items.isEmpty {
                Text("This message is no longer available.")
                    .foregroundStyle(Theme.textSecondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(items) { entry in
                                TimelineEntryView(layout: layout, entry: entry, workspace: workspace, inThread: true, highlightedPostId: workspace.highlightedPostId)
                            }
                        }
                        .padding(.vertical, 8)
                        .environment(activity)
                        .background { WheelScrolling(activity: activity) { activity.wheelActive = $0 } }
                    }
                    .onScrollPhaseChange { _, phase in activity.phase = phase }
                    .defaultScrollAnchor(.top, for: .alignment)
                    .defaultScrollAnchor(.bottom, for: .initialOffset)
                    .defaultScrollAnchor(.bottom, for: .sizeChanges)
                    .onChange(of: ThreadScrollTarget.target(highlighted: workspace.highlightedPostId, items: items), initial: true) { _, target in
                        guard let target else { return }
                        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(target, anchor: .center) }
                    }
                }
            }
            if let root {
                LiveTypingIndicator(session: session, channelId: root.channelId, parentId: rootId)
                ComposerView(state: workspace.composer(for: ComposerTarget(channelId: root.channelId, rootId: rootId)), workspace: workspace, placeholder: "Reply…")
                    .id(rootId)
            }
        }
    }
}

enum ThreadScrollTarget {
    static func target<Row>(highlighted: String?, items: [TimelineElement<Row>]) -> String? {
        guard let highlighted, items.contains(where: { $0.id == highlighted }) else { return nil }
        return highlighted
    }
}

struct SearchPane: View {
    let workspace: Workspace

    var body: some View {
        let results = workspace.searchResults
        VStack(spacing: 0) {
            PaneHeader(title: "Search Results", subtitle: workspace.searchedTerms) { workspace.closeRightPane() }
            if workspace.isSearching {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if results.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").scaledFont(28).foregroundStyle(Theme.textSecondary)
                    Text("No results for “\(workspace.searchedTerms)”").foregroundStyle(Theme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(results) { post in
                            SearchResultRow(workspace: workspace, post: post)
                        }
                    }
                }
            }
        }
    }
}

struct SearchResultRow: View {
    let workspace: Workspace
    let post: Post
    var closePins: (() -> Void)?
    @State private var hovering = false

    func anchor(_ kind: ProfileAnchor.Kind) -> ProfileAnchor {
        let surface: ProfileAnchor.Surface = closePins != nil ? .pinned : workspace.rightPane == .savedPosts ? .saved : .search
        return ProfileAnchor(surface: surface, kind: kind, id: post.id)
    }

    var previewBlocks: [MessageBlock] {
        if post.isBurnOnRead { return [.paragraph(AttributedString("Burn-on-read message"))] }
        if post.isDeleted { return [.paragraph(AttributedString("Message deleted"))] }
        let blocks = workspace.renderCache.blocks(for: post, context: workspace.markupContext())
        if blocks.isEmpty && attachments.isEmpty { return [.paragraph(AttributedString(post.fileIds.isEmpty ? "Attachment" : "File"))] }
        guard closePins != nil, !blocks.isEmpty else { return blocks }
        return [.paragraph(Self.compactText(blocks))]
    }

    var attachments: [FileInfo] {
        post.isBurnOnRead || post.isDeleted ? [] : post.metadata.files.filter { !$0.id.isEmpty }
    }

    static func compactText(_ blocks: [MessageBlock]) -> AttributedString {
        var result = AttributedString()
        func append(_ text: AttributedString) {
            guard !text.characters.isEmpty, result.characters.count <= 200 else { return }
            if !result.characters.isEmpty { result.append(AttributedString(" ")) }
            let end = text.characters.index(text.startIndex, offsetBy: 201 - result.characters.count, limitedBy: text.endIndex) ?? text.endIndex
            result.append(AttributedString(text[..<end]))
        }
        func visit(_ blocks: [MessageBlock]) {
            for block in blocks {
                if result.characters.count > 200 { break }
                switch block {
                case .paragraph(let text), .heading(_, let text):
                    append(text)
                case .quote(let children):
                    visit(children)
                case .list(_, _, let items):
                    for item in items { visit(item) }
                case .table(let header, let rows):
                    for cell in header { append(cell) }
                    for row in rows { for cell in row { append(cell) } }
                case .image(let url, let alt):
                    var text = AttributedString(alt.isEmpty ? url.lastPathComponent : alt)
                    if let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" { text.link = url }
                    append(text)
                case .code(_, let code):
                    append(AttributedString(code))
                case .thematicBreak:
                    break
                }
            }
        }
        visit(blocks)
        if result.characters.count > 200 {
            let end = result.characters.index(result.startIndex, offsetBy: 200)
            result = AttributedString(result[..<end]) + AttributedString("…")
        }
        return result
    }

    var body: some View {
        let session = workspace.session
        let request = workspace.profileRequest(for: post)
        let name = session.displayName(for: post)
        VStack(alignment: .leading, spacing: 4) {
            header
            HStack(alignment: .top, spacing: 8) {
                profileTrigger(.avatar, request: request) {
                    Avatar(url: request.flatMap { workspace.profileAvatarURL(for: $0) },
                           client: session.client, name: name, size: 28,
                           status: request?.hideStatus == false ? session.statuses[post.userId] : nil,
                           statusRing: hovering ? Theme.hover : Theme.content)
                }
                VStack(alignment: .leading, spacing: 2) {
                    profileTrigger(.name, request: request) {
                        Text(name).scaledFont(13, weight: .semibold).foregroundStyle(Theme.textPrimary).lineLimit(1)
                    }
                    message
                    ForEach(attachments) { file in
                        Button {
                            Task { await preview(file) }
                        } label: {
                            Label(file.name, systemImage: "paperclip")
                                .scaledFont(12).foregroundStyle(Theme.link).lineLimit(1).truncationMode(.middle)
                        }
                        .buttonStyle(.plain)
                        .pointerStyle(.link)
                        .help("Preview \(file.name)")
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            (hovering ? Theme.hover : Color.clear)
                .contentShape(Rectangle())
                .onTapGesture(perform: jump)
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.separator).frame(height: 1) }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Jump to Message", action: jump)
            if session.canSavePost(post) {
                if !post.message.isEmpty { Button("Copy Text") { workspace.copyText(post) } }
                Button("Copy Link") { workspace.copyLink(post) }
            }
        }
    }

    private var header: some View {
        let session = workspace.session
        let channel = session.channels[post.channelId]
        return HStack(spacing: 4) {
            Button(action: jump) {
                HStack(spacing: 4) {
                    if let channel { ChannelGlyph(channel: channel, session: session, size: 10) }
                    Text(channel.map { session.displayName(channel: $0) } ?? "Unknown channel")
                        .scaledFont(11, weight: .semibold)
                        .lineLimit(1)
                    if post.isReply { Image(systemName: "arrowshape.turn.up.left").accessibilityLabel("Reply") }
                    Spacer(minLength: 0)
                    Text(TimeFormatting.short(post.createAt.mattermostDate, now: workspace.now(), calendar: workspace.calendar))
                        .scaledFont(11)
                    Text("Jump").scaledFont(11, weight: .medium).foregroundStyle(Theme.link)
                }
                .foregroundStyle(Theme.textSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help("Jump to message")
            if session.posts[post.id] != nil, session.canSavePost(post) {
                SavePostButton(session: session, postId: post.id)
            }
            if closePins != nil {
                IconButton(systemName: "pin.slash", help: "Unpin from Channel") {
                    Task { await session.setPinned(postId: post.id, pinned: false) }
                }
                .accessibilityLabel("Unpin from Channel")
                .disabled(session.pendingPins.contains(post.id))
            }
        }
    }

    @ViewBuilder
    private var message: some View {
        let blocks = previewBlocks
        let content = MessageBody(blocks: blocks, client: workspace.session.client)
            .lineLimit(closePins == nil ? 6 : 3)
        if blocks.count == 1, case .paragraph(let text) = blocks[0], !text.runs.contains(where: { $0.link != nil }) {
            content.onTapGesture(perform: jump)
        } else {
            content.mentionProfiles(workspace: workspace, anchor: anchor(.mention), channelId: post.channelId)
        }
    }

    func preview(_ file: FileInfo) async {
        let files = attachments
        guard files.contains(file) else { return }
        closePins?()
        await workspace.previewChannelFile(file, gallery: files)
    }

    func jump() {
        closePins?()
        Task { await workspace.jump(to: post) }
    }

    @ViewBuilder
    func profileTrigger<Label: View>(_ kind: ProfileAnchor.Kind, request: ProfilePopoverRequest?, @ViewBuilder label: @escaping () -> Label) -> some View {
        if let request {
            ProfilePopoverTrigger(workspace: workspace, anchor: anchor(kind), request: request, arrowEdge: .leading, label: label)
                .accessibilityLabel("View profile for \(workspace.session.displayName(for: post))")
        } else {
            label()
        }
    }
}

struct QuickSwitcherView: View {
    @Bindable var workspace: Workspace
    @State private var selection = 0
    @FocusState private var focused: Bool

    var body: some View {
        let results = QuickSwitcher.results(workspace.quickSwitchItems(), query: workspace.quickSwitcherQuery)
        ZStack(alignment: .top) {
            Theme.overlayDim
                .ignoresSafeArea()
                .onTapGesture { close() }
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.textSecondary)
                    TextField("Find channels and direct messages", text: $workspace.quickSwitcherQuery)
                        .textFieldStyle(.plain)
                        .scaledFont(16)
                        .focused($focused)
                        .onSubmit { choose(results) }
                        .onKeyPress(.downArrow) { move(1, count: results.count); return .handled }
                        .onKeyPress(.upArrow) { move(-1, count: results.count); return .handled }
                        .onKeyPress(.escape) { close(); return .handled }
                }
                .padding(.horizontal, 16)
                .frame(height: 48)
                Rectangle().fill(Theme.separator).frame(height: 1)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                                QuickSwitchRow(item: item, selected: index == selection)
                                    .id(item.id)
                                    .contentShape(Rectangle())
                                    .onTapGesture { selection = index; choose(results) }
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .frame(maxHeight: 360)
                    .onChange(of: selection) { _, index in
                        if results.indices.contains(index) { proxy.scrollTo(results[index].id) }
                    }
                }
                if results.isEmpty {
                    Text("No matches").foregroundStyle(Theme.textSecondary).padding(18)
                }
                HStack(spacing: 14) {
                    Text("↑↓ to navigate")
                    Text("↵ to select")
                    Text("esc to dismiss")
                }
                .scaledFont(11)
                .foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.03))
            }
            .frame(width: 560)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.popover))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border))
            .shadow(color: .black.opacity(0.5), radius: 24, y: 8)
            .padding(.top, 90)
        }
        .onAppear { focused = true }
        .onChange(of: workspace.quickSwitcherQuery) { selection = 0 }
    }

    func move(_ delta: Int, count: Int) {
        selection = QuickSwitcher.moveSelection(selection, by: delta, count: count)
    }

    func choose(_ results: [QuickSwitchItem]) {
        guard results.indices.contains(selection) else { return }
        let id = results[selection].channelId
        close()
        Task { await workspace.select(channelId: id) }
    }

    func close() {
        workspace.showQuickSwitcher = false
    }
}

struct QuickSwitchRow: View {
    let item: QuickSwitchItem
    let selected: Bool

    var icon: String {
        switch item.kind {
        case .open: return "globe"
        case .private: return "lock.fill"
        case .direct: return "person.fill"
        case .group: return "person.2.fill"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).scaledFont(12).foregroundStyle(Theme.textSecondary).frame(width: 18)
            Text(item.title)
                .scaledFont(14, weight: item.unread ? .semibold : .regular)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            if !item.subtitle.isEmpty {
                Text(item.subtitle).scaledFont(12).foregroundStyle(Theme.textSecondary).lineLimit(1)
            }
            Spacer()
            if item.mentions > 0 { CountBadge(count: item.mentions) }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 34)
        .background(selected ? Theme.accent.opacity(0.28) : .clear)
    }
}
