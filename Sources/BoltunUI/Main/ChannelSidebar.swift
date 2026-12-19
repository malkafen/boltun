import BoltunKit
import SwiftUI

struct SidebarRowModel: Equatable, Identifiable {
    enum Icon: Equatable {
        case open
        case `private`
        case archived
        case group
        case direct(userId: String, status: UserStatusValue, avatarURL: URL?)
    }

    var id: String
    var title: String
    var icon: Icon
    var unread: Bool
    var mentions: Int
    var muted: Bool
    var selected: Bool
    var favorite: Bool
    var isDirect: Bool

    @MainActor
    static func make(channelId: String, session: ServerSession) -> SidebarRowModel? {
        guard let channel = session.channels[channelId] else { return nil }
        let unread = session.unread(channelId: channelId)
        let icon: Icon
        if channel.isArchived {
            icon = .archived
        } else {
            switch channel.type {
            case .open: icon = .open
            case .private: icon = .private
            case .group: icon = .group
            case .direct:
                let partner = channel.directPartnerId(me: session.myId) ?? ""
                icon = .direct(
                    userId: partner,
                    status: session.statuses[partner] ?? .offline,
                    avatarURL: partner.isEmpty ? nil : session.client.profileImageURL(userId: partner, lastPictureUpdate: session.users[partner]?.lastPictureUpdate ?? 0)
                )
            }
        }
        return SidebarRowModel(
            id: channelId,
            title: session.displayName(channel: channel),
            icon: icon,
            unread: unread.unread,
            mentions: unread.mentions,
            muted: session.members[channelId]?.isMuted ?? false,
            selected: channelId == session.currentChannelId,
            favorite: session.isFavorite(channelId: channelId),
            isDirect: channel.type.isDirectOrGroup
        )
    }

    var profileRequest: ProfilePopoverRequest? {
        guard case .direct(let userId, _, _) = icon, !userId.isEmpty else { return nil }
        return ProfilePopoverRequest(userId: userId, channelId: id)
    }

    var profileAnchor: ProfileAnchor { ProfileAnchor(surface: .sidebar, kind: .avatar, id: id) }

    static func visibleIds(section: SidebarSection, rows: [String: SidebarRowModel]) -> [String] {
        guard section.collapsed else { return section.channelIds }
        return section.channelIds.filter { id in
            guard let row = rows[id] else { return false }
            return row.selected || row.unread || row.mentions > 0
        }
    }
}

struct ChannelSidebar: View {
    let workspace: Workspace
    @State private var drag = SidebarDragState()

    static func visibleSections(_ sections: [SidebarSection]) -> [SidebarSection] {
        sections.filter { $0.type != .favorites || !$0.channelIds.isEmpty }
    }

    var body: some View {
        let session = workspace.session
        let all = session.sidebar
        let sections = Self.visibleSections(all)
        let order = session.currentTeamId.flatMap { session.categories[$0] }?.map(\.id) ?? []
        let rows = Dictionary(uniqueKeysWithValues: sections.flatMap(\.channelIds).compactMap { id in SidebarRowModel.make(channelId: id, session: session).map { (id, $0) } })
        VStack(spacing: 0) {
            SidebarHeader(workspace: workspace)
            HStack(spacing: 4) {
                FindChannelButton { workspace.openQuickSwitcher() }
                IconButton(systemName: workspace.rightPane == .savedPosts ? "bookmark.fill" : "bookmark", help: "Saved Messages") {
                    workspace.toggleSavedPosts()
                }
                .accessibilityLabel("Saved Messages")
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(sections) { section in
                        let menu = SidebarCategoryMenu(model: .make(section: section, visible: sections, order: order), session: session)
                        SidebarSectionHeader(section: section, menu: menu) {
                            Task { await session.setCategoryCollapsed(section.id, collapsed: !section.collapsed) }
                        } onAdd: {
                            if section.type == .directMessages { workspace.showDirectMessages = true } else { workspace.showBrowseChannels = true }
                        }
                        .overlay { SidebarSectionDropIndicator(drag: drag, sectionId: section.id) }
                        .contextMenu { menu }
                        .onDrag { drag.begin(.category(section.id)) }
                        .onDrop(of: [.plainText], delegate: dropDelegate(.header(section.id)))
                        ForEach(SidebarRowModel.visibleIds(section: section, rows: rows), id: \.self) { id in
                            if let row = rows[id] {
                                SidebarRow(row: row, workspace: workspace) {
                                    Task { await workspace.select(channelId: id) }
                                }
                                .equatable()
                                .overlay { SidebarRowDropIndicator(drag: drag, rowId: id) }
                                .contextMenu {
                                    SidebarContextMenu(workspace: workspace, row: row,
                                                       move: .make(channelId: id, isDirect: row.isDirect, sections: all),
                                                       offersProfile: true)
                                }
                                .onDrag { drag.begin(.channel(id)) }
                                .onDrop(of: [.plainText], delegate: dropDelegate(.channel(id, section: section.id)))
                            }
                        }
                    }
                    SidebarEndDropZone(drag: drag)
                        .onDrop(of: [.plainText], delegate: dropDelegate(.end))
                }
                .animation(.easeOut(duration: 0.15), value: sections.map(\.channelIds))
                .animation(.easeOut(duration: 0.15), value: sections.map(\.id))
                .background { WheelScrolling() }
            }
        }
        .background(Theme.sidebar)
    }

    func dropDelegate(_ target: SidebarDropTarget) -> SidebarDropDelegate {
        let session = workspace.session
        return SidebarDropDelegate(target: target, drag: drag) { item, target in
            session.sidebarDropPlan(item, onto: target)
        } perform: { action in
            Task { await session.perform(action) }
        }
    }
}

struct SidebarContextMenu: View {
    let workspace: Workspace
    let row: SidebarRowModel
    var move: SidebarChannelMenuModel?
    var offersProfile = false

    func showProfile() {
        guard offersProfile, let request = row.profileRequest else { return }
        workspace.showProfile(request, anchor: row.profileAnchor)
    }

    var body: some View {
        let session = workspace.session
        if offersProfile, row.profileRequest != nil {
            Button("View Profile", action: showProfile)
            Divider()
        }
        Button(row.favorite ? "Remove from Favorites" : "Add to Favorites") {
            Task { await session.setFavorite(channelId: row.id, favorite: !row.favorite) }
        }
        Button("Mark as Read") { Task { await session.markViewed(channelId: row.id) } }
            .disabled(!row.unread && row.mentions == 0)
        if let channel = session.channels[row.id], !row.isDirect {
            Button("Copy Link") { workspace.copyLink(channel) }
        }
        Divider()
        ChannelNotifyMenuItems(workspace: workspace, channelId: row.id, isDirect: row.isDirect)
        if let move {
            Divider()
            SidebarChannelMoveItems(channelId: row.id, model: move, session: session)
        }
        Divider()
        if row.isDirect {
            Button("Close Conversation") { Task { await workspace.closeConversation(channelId: row.id) } }
        } else if session.channels[row.id]?.name != "town-square" {
            Button("Leave Channel", role: .destructive) { Task { await session.leave(channelId: row.id) } }
        }
    }
}

extension Workspace {
    func closeConversation(channelId: String) async {
        guard let channel = session.channels[channelId] else { return }
        if channel.type == .direct, let partner = channel.directPartnerId(me: session.myId) {
            await session.savePreference(category: PreferenceCategory.directChannelShow, name: partner, value: "false")
        } else if channel.type == .group {
            await session.savePreference(category: PreferenceCategory.groupChannelShow, name: channelId, value: "false")
        }
        if session.currentChannelId == channelId {
            if let next = navigationOrder.first(where: { $0 != channelId }) { await select(channelId: next) }
        }
    }
}

struct SidebarHeader: View {
    @Environment(\.interfaceScale) private var scale
    let workspace: Workspace
    @Environment(\.appRouter) private var router

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                let session = workspace.session
                if let tile = TeamTileModel.make(session: session).first(where: \.selected) {
                    Section("Team") {
                        TeamTileMenu(tile: tile, session: session)
                    }
                }
                if let router {
                    ServerMenuItems(model: router.model, onAddServer: router.presentAddServer)
                }
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(teamName)
                            .scaledFont(15, weight: .bold)
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "chevron.down")
                            .scaledFont(10, weight: .bold)
                            .foregroundStyle(Theme.textSecondary)
                            .fixedSize()
                    }
                    if let serverName {
                        Text(serverName)
                            .scaledFont(11)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .help([teamName, serverName].compactMap(\.self).joined(separator: " — ") + " — team options and servers")
            Spacer(minLength: 4)
            MyStatusMenu(workspace: workspace)
            Menu {
                Button("Browse Channels") { workspace.showBrowseChannels = true }
                Button("New Direct Message") { workspace.showDirectMessages = true }
            } label: {
                Image(systemName: "square.and.pencil")
                    .scaledFont(13, weight: .semibold)
                    .foregroundStyle(Theme.textPrimary)
                    .frame(width: scale.size(28), height: scale.size(28))
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Browse channels or start a direct message")
        }
        .padding(.horizontal, 14)
        .frame(minHeight: scale.size(52))
    }

    var teamName: String { workspace.session.currentTeam?.displayName ?? "Boltun" }

    var serverName: String? { router?.model.selectedServer?.name }
}

struct MyStatusMenu: View {
    @Environment(\.interfaceScale) private var scale
    let workspace: Workspace
    @Environment(\.appRouter) private var router

    var session: ServerSession { workspace.session }

    var profileAnchor: ProfileAnchor { ProfileAnchor(surface: .sidebar, kind: .name, id: session.myId) }

    func showMyProfile() {
        guard let me = session.me else { return }
        workspace.showProfile(ProfilePopoverRequest(userId: me.id), anchor: profileAnchor)
    }

    var status: UserStatusValue { session.statuses[session.myId] ?? .offline }

    var avatarURL: URL? {
        session.me.map { session.client.profileImageURL(userId: $0.id, lastPictureUpdate: $0.lastPictureUpdate) }
    }

    var body: some View {
        let current = status
        Menu {
            if let me = session.me {
                Button("View Profile (@\(me.username))", action: showMyProfile)
                Divider()
            }
            ForEach(UserStatusValue.selectable, id: \.self) { option in
                Button {
                    Task { await session.setStatus(option) }
                } label: {
                    if option == current {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
            if let router {
                Divider()
                Button("Settings…") { router.openSettings() }
            }
        } label: {
            Avatar(url: avatarURL, client: session.client, name: session.me?.username ?? "", size: scale.size(26), status: current)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .pointerStyle(.link)
        .help("Your profile and status: \(current.title)")
        .accessibilityLabel("Profile and status, currently \(current.title)")
        .onDisappear { workspace.profileBinding(for: profileAnchor).wrappedValue = false }
        .popover(isPresented: workspace.profileBinding(for: profileAnchor), arrowEdge: .bottom) {
            if let me = session.me {
                ProfilePopoverView(workspace: workspace, request: ProfilePopoverRequest(userId: me.id))
            }
        }
    }
}

struct FindChannelButton: View {
    @Environment(\.interfaceScale) private var scale
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").scaledFont(11, weight: .semibold)
                ViewThatFits(in: .horizontal) {
                    HStack {
                        Text("Find channel").scaledFont(12.5)
                        Spacer(minLength: 0)
                        Text("⌘K").scaledFont(11, weight: .medium).opacity(0.7)
                    }
                    Text("Find channel").scaledFont(12.5).lineLimit(1)
                    Text("Find").scaledFont(12.5).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(Theme.sidebarText)
            .padding(.horizontal, 10)
            .frame(minHeight: scale.size(28))
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.07)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SidebarMoreMenu<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu(content: content) {
            Image(systemName: "ellipsis")
                .scaledFont(12, weight: .semibold)
                .foregroundStyle(Theme.sidebarText)
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(title)
        .accessibilityLabel(title)
    }
}

struct SidebarSectionHeader: View {
    let section: SidebarSection
    var menu: SidebarCategoryMenu?
    let onToggle: () -> Void
    let onAdd: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.down")
                        .scaledFont(8.5, weight: .bold)
                        .rotationEffect(.degrees(section.collapsed ? -90 : 0))
                        .frame(width: 10)
                    Text(section.title.uppercased())
                        .scaledFont(11, weight: .semibold)
                        .tracking(0.3)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 14)
                .frame(minHeight: 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(section.collapsed ? "Expand" : "Collapse") \(section.title)")
            if hovering, let menu {
                SidebarMoreMenu(title: "Options for \(section.title)") { menu }
            }
            if hovering && (section.type == .directMessages || section.type == .channels) {
                Button(action: onAdd) {
                    Image(systemName: "plus").scaledFont(11, weight: .semibold)
                        .frame(width: 22, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(section.type == .directMessages ? "Write a direct message" : "Browse channels")
            }
        }
        .foregroundStyle(Theme.sidebarSectionTitle)
        .padding(.trailing, 10)
        .padding(.top, 11)
        .padding(.bottom, 1)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

struct SidebarRow: View, Equatable {
    @Environment(\.interfaceScale) private var scale
    let row: SidebarRowModel
    let workspace: Workspace
    let action: () -> Void
    @State private var hovering = false

    nonisolated static func == (lhs: SidebarRow, rhs: SidebarRow) -> Bool {
        MainActor.assumeIsolated { lhs.workspace === rhs.workspace && lhs.row == rhs.row }
    }

    var emphasized: Bool { row.selected || row.unread || row.mentions > 0 }

    var dimming: Double { row.muted && !emphasized ? 0.5 : 1 }

    var body: some View {
        HStack(spacing: 0) {
            if let request = row.profileRequest {
                ProfilePopoverTrigger(workspace: workspace, anchor: row.profileAnchor, request: request) {
                    icon.frame(width: scale.size(20), height: scale.size(20))
                        .opacity(dimming)
                        .padding(.leading, 16)
                        .padding(.trailing, 4)
                        .frame(minHeight: scale.size(30))
                }
                .help("View profile of \(row.title)")
                .accessibilityLabel("View profile of \(row.title)")
                .onDisappear { workspace.profileBinding(for: row.profileAnchor).wrappedValue = false }
            }
            Button(action: action) {
                HStack(spacing: 8) {
                    if row.profileRequest == nil {
                        icon.frame(width: scale.size(20), height: scale.size(20)).opacity(dimming)
                    }
                    Text(row.title)
                        .scaledFont(13.5, weight: emphasized && !row.selected ? .semibold : .regular)
                        .foregroundStyle(emphasized ? Theme.sidebarTextUnread : Theme.sidebarText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .opacity(dimming)
                    Spacer(minLength: 4)
                    if row.muted {
                        MutedBellIcon().opacity(dimming)
                    }
                    if row.mentions > 0 {
                        CountBadge(count: row.mentions, color: Theme.mentionBadge)
                    }
                }
                .padding(.leading, row.profileRequest == nil ? 16 : 4)
                .padding(.trailing, hovering ? 4 : 14)
                .frame(minHeight: scale.size(30))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if hovering {
                SidebarMoreMenu(title: "Options for \(row.title)") {
                    SidebarContextMenu(workspace: workspace, row: row,
                                       move: .make(channelId: row.id, isDirect: row.isDirect, sections: workspace.session.sidebar),
                                       offersProfile: true)
                }
                .padding(.trailing, 10)
            }
        }
        .background(background)
        .overlay(alignment: .leading) {
            if row.selected { Rectangle().fill(Theme.accent).frame(width: 3).allowsHitTesting(false) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    var background: Color {
        if row.selected { return Theme.sidebarActive }
        return hovering ? Theme.sidebarHover : .clear
    }

    @ViewBuilder var icon: some View {
        let tint = emphasized ? Theme.sidebarTextUnread : Theme.sidebarText.opacity(0.8)
        switch row.icon {
        case .open: Image(systemName: "globe").scaledFont(12.5).foregroundStyle(tint)
        case .private: Image(systemName: "lock.fill").scaledFont(12).foregroundStyle(tint)
        case .archived: Image(systemName: "archivebox").scaledFont(12).foregroundStyle(tint)
        case .group:
            Text("\(row.title.split(separator: ",").count)")
                .scaledFont(10.5, weight: .bold)
                .foregroundStyle(tint)
                .frame(width: 18, height: 18)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.14)))
        case .direct(_, let status, let avatarURL):
            Avatar(url: avatarURL, client: workspace.session.client, name: row.title, size: scale.size(20), status: status)
        }
    }
}
