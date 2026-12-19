import BoltunKit
import BoltunMarkup
import SwiftUI
import UniformTypeIdentifiers

struct ChannelView: View {
    let workspace: Workspace
    var compactHeader = false
    @State private var dropTargeted = false

    var body: some View {
        let session = workspace.session
        VStack(spacing: 0) {
            if let channel = session.currentChannel {
                ChannelHeader(workspace: workspace, channel: channel, compact: compactHeader)
                ConnectionBanners(workspace: workspace)
                MessageListView(workspace: workspace, channelId: channel.id)
                    .id(channel.id)
                LiveTypingIndicator(session: session, channelId: channel.id)
                if channel.isArchived {
                    Text("You are viewing an archived channel. New messages cannot be posted.")
                        .scaledFont(12.5)
                        .foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(14)
                } else {
                    ComposerView(
                        state: workspace.composer(for: ComposerTarget(channelId: channel.id)),
                        workspace: workspace,
                        placeholder: "Write to \(session.displayName(channel: channel))"
                    )
                    .id(channel.id)
                }
            } else {
                ConnectionBanners(workspace: workspace)
                EmptyChannelView(workspace: workspace)
            }
        }
        .background(Theme.content)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            guard let channelId = session.currentChannelId else { return false }
            let composer = workspace.composer(for: ComposerTarget(channelId: channelId))
            guard composer.canAttach else { return false }
            FileDrop.load(providers) { urls in composer.attach(fileURLs: urls) }
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .background(Theme.accent.opacity(0.08))
                    .overlay(Label("Drop files to upload", systemImage: "arrow.up.doc").scaledFont(15, weight: .semibold).foregroundStyle(Theme.textPrimary))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }
}

enum FileDrop {
    @MainActor
    static func load(_ providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) {
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in completion([url]) }
            }
        }
    }
}

struct EmptyChannelView: View {
    let workspace: Workspace

    var body: some View {
        let session = workspace.session
        VStack(spacing: 10) {
            if session.connection == .connecting || (session.connection == .connected && session.currentTeamId != nil) {
                ProgressView().controlSize(.regular)
                Text("Loading…").foregroundStyle(Theme.textSecondary)
            } else if session.teams.isEmpty && session.connection == .connected {
                Image(systemName: "person.3").scaledFont(34).foregroundStyle(Theme.textSecondary)
                Text("You are not a member of any team on this server.").foregroundStyle(Theme.textSecondary)
            } else {
                Image(systemName: "bubble.left.and.bubble.right").scaledFont(34).foregroundStyle(Theme.textSecondary)
                Text("Select a channel to start messaging").foregroundStyle(Theme.textSecondary)
            }
        }
        .scaledFont(13)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ChannelHeader: View {
    @Environment(\.interfaceScale) private var scale
    let workspace: Workspace
    let channel: Channel
    var compact = false

    var body: some View {
        let session = workspace.session
        let favorite = session.isFavorite(channelId: channel.id)
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if let profile = ProfilePresentation.direct(channel, me: session.myId, surface: .header) {
                        DirectProfileButton(workspace: workspace, channel: channel, profile: profile)
                            .id(channel.id)
                            .contextMenu { ChannelHeaderActions(workspace: workspace, channel: channel) }
                    }
                    ChannelHeaderMenu(workspace: workspace, channel: channel, showsTitle: true)
                    Button {
                        Task { await session.setFavorite(channelId: channel.id, favorite: !favorite) }
                    } label: {
                        Image(systemName: favorite ? "star.fill" : "star")
                            .scaledFont(12)
                            .foregroundStyle(favorite ? Theme.away : Theme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .help(favorite ? "Remove from Favorites" : "Add to Favorites")
                    if channel.type != .direct {
                        ChannelMembersButton(count: workspace.memberCounts[channel.id], active: workspace.showsMembers) {
                            workspace.toggleMembers()
                        }
                    }
                    if session.isMuted(channelId: channel.id) {
                        Button {
                            Task { await session.setMuted(channelId: channel.id, false) }
                        } label: {
                            MutedBellIcon(size: 11.5).frame(width: 20, height: 22).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Unmute")
                        .help(ChannelNotifyLabels.muteTitle(muted: true, isDirect: channel.type.isDirectOrGroup))
                    }
                    PinnedPostsButton(workspace: workspace, channelId: channel.id)
                        .id(channel.id)
                    if workspace.isChannelFilesEnabled {
                        ChannelFilesHeaderButton(active: workspace.channelFilesChannelId != nil) {
                            Task { await workspace.toggleChannelFiles() }
                        }
                    }
                    ChannelHeaderMenu(workspace: workspace, channel: channel)
                }
                let subtitle = ChannelHeader.subtitle(for: channel)
                if !subtitle.isEmpty {
                    ChannelDescriptionButton(workspace: workspace, channel: channel, subtitle: subtitle)
                        .id(channel.id)
                }
            }
            .layoutPriority(1)
            if !compact { Spacer(minLength: 12) }
            SearchField(text: Binding(get: { workspace.searchQuery }, set: { workspace.searchQuery = $0 }), placeholder: "Search messages", focusRequest: workspace.searchFocusRequest) {
                Task { await workspace.search() }
            }
            .frame(minWidth: 105, idealWidth: 230, maxWidth: compact ? .infinity : 230)
        }
        .padding(.vertical, compact ? 8 : 0)
        .padding(.horizontal, compact ? 12 : 18)
        .frame(minHeight: scale.size(56))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.separator).frame(height: 1) }
        .task(id: channel.id) { await workspace.loadMemberCount(channelId: channel.id) }
    }

    static func subtitle(for channel: Channel) -> String {
        let header = MessageRenderer.plainText(channel.header).replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if !header.isEmpty { return header }
        return channel.purpose.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }
}

struct DirectProfileButton: View {
    @Environment(\.interfaceScale) private var scale
    let workspace: Workspace
    let channel: Channel
    let profile: ProfilePresentation

    var body: some View {
        let session = workspace.session
        let name = session.displayName(channel: channel)
        let intro = profile.anchor.surface == .intro
        ProfilePopoverTrigger(workspace: workspace, anchor: profile.anchor, request: profile.request, arrowEdge: .bottom) {
            HStack(spacing: 10) {
                Avatar(url: workspace.profileAvatarURL(for: profile.request), client: session.client,
                       name: name, size: scale.size(intro ? 36 : 24), status: session.statuses[profile.request.userId] ?? .offline,
                       statusRing: Theme.content)
                if intro {
                    Text(name).scaledFont(22, weight: .bold).foregroundStyle(Theme.textPrimary)
                }
            }
        }
        .help("View profile for \(name)")
        .accessibilityLabel("View profile for \(name)")
        .onDisappear { workspace.profileBinding(for: profile.anchor).wrappedValue = false }
    }
}

struct ChannelDescriptionButton: View {
    let workspace: Workspace
    let channel: Channel
    let subtitle: String
    @State private var expanded = false

    var body: some View {
        Button { expanded = true } label: {
            Text(subtitle)
                .scaledFont(12)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .help(subtitle)
        .popover(isPresented: $expanded, arrowEdge: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Self.sections(channel), id: \.self) { section in
                        MessageBody(blocks: MessageRenderer.render(section, context: workspace.markupContext()),
                                    client: workspace.session.client)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .mentionProfiles(workspace: workspace, anchor: .init(surface: .header, kind: .mention, id: channel.id), channelId: channel.id)
                .padding(16)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: 380)
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    static func sections(_ channel: Channel) -> [String] {
        let header = channel.header.trimmingCharacters(in: .whitespacesAndNewlines)
        let purpose = channel.purpose.trimmingCharacters(in: .whitespacesAndNewlines)
        return [header, purpose == header ? "" : purpose].filter { !$0.isEmpty }
    }
}

struct ChannelMembersButton: View {
    let count: Int?
    let active: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(count.map(String.init) ?? "-", systemImage: active ? "person.fill" : "person")
                .scaledFont(11.5, weight: .medium)
                .monospacedDigit()
                .fixedSize()
                .foregroundStyle(active ? Theme.link : hovering ? Theme.textPrimary : Theme.textSecondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).fill(background))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Members")
        .accessibilityLabel(count.map { "\($0) members" } ?? "Members")
        .onHover { hovering = $0 }
    }

    private var background: Color {
        if active { return Theme.link.opacity(0.16) }
        return hovering ? Color.white.opacity(0.08) : .clear
    }
}

struct SearchField: View {
    @Environment(\.interfaceScale) private var scale
    @Binding var text: String
    var placeholder = "Search"
    var focusRequest = 0
    let onSubmit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .scaledFont(11.5, weight: .semibold)
                .foregroundStyle(Theme.textSecondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .scaledFont(12.5)
                .focused($focused)
                .onSubmit(onSubmit)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .frame(minHeight: scale.size(28))
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.separator))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(focused ? Theme.accent.opacity(0.8) : .clear))
        .onChange(of: focusRequest) { focused = true }
    }
}

struct ChannelGlyph: View {
    let channel: Channel
    let session: ServerSession
    var size: CGFloat = 13

    var body: some View {
        switch channel.type {
        case .open:
            Image(systemName: channel.isArchived ? "archivebox" : "globe").font(.system(size: size)).foregroundStyle(Theme.textSecondary)
        case .private:
            Image(systemName: channel.isArchived ? "archivebox" : "lock.fill").font(.system(size: size)).foregroundStyle(Theme.textSecondary)
        case .group:
            Image(systemName: "person.2.fill").font(.system(size: size)).foregroundStyle(Theme.textSecondary)
        case .direct:
            if let partner = channel.directPartnerId(me: session.myId) {
                StatusDot(status: session.statuses[partner] ?? .offline, size: size - 1)
            }
        }
    }
}

struct ConnectionBanners: View {
    let workspace: Workspace

    var body: some View {
        let session = workspace.session
        VStack(spacing: 0) {
            switch session.connection {
            case .reconnecting:
                Banner(style: .warning, text: "Connection lost. Reconnecting…")
            case .failed(let message):
                Banner(style: .error, text: "Cannot connect to server: \(message)", actionTitle: "Retry") {
                    Task { await session.start() }
                }
            default:
                EmptyView()
            }
            if let error = workspace.visibleError {
                Banner(style: .error, text: error, onDismiss: { workspace.dismissError() })
            }
        }
    }
}

struct LiveTypingIndicator: View {
    let session: ServerSession
    let channelId: String
    var parentId = ""

    var body: some View {
        if session.typing[parentId.isEmpty ? channelId : "\(channelId):\(parentId)"]?.isEmpty ?? true {
            TypingIndicator(names: [])
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                TypingIndicator(names: session.typingUsers(channelId: channelId, parentId: parentId))
            }
        }
    }
}

struct TypingIndicator: View {
    let names: [String]

    var body: some View {
        Text(TypingText.text(for: names) ?? " ")
            .scaledFont(11.5)
            .foregroundStyle(Theme.textSecondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .frame(minHeight: 18)
    }
}
