import BoltunKit
import SwiftUI

struct BrowseChannelsSheet: View {
    let workspace: Workspace
    @State private var channels: [Channel] = []
    @State private var loading = true
    @State private var filter = ""
    @State private var expandedId: String?
    @State var creation: ChannelCreationModel?
    @Environment(\.dismiss) private var dismiss

    static func filtered(_ channels: [Channel], query: String) -> [Channel] {
        let trimmed = query.trimmingCharacters(in: .whitespaces).lowercased()
        let sorted = channels.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        guard !trimmed.isEmpty else { return sorted }
        return sorted.filter { $0.displayName.lowercased().contains(trimmed) || $0.name.contains(trimmed) || $0.purpose.lowercased().contains(trimmed) }
    }

    var body: some View {
        let session = workspace.session
        VStack(spacing: 0) {
            if let creation {
                ChannelCreationView(model: creation, back: { self.creation = nil }, onCreated: { dismiss() })
            } else {
                browser
            }
        }
        .padding(18)
        .frame(width: 520, height: 480)
        .background(Theme.content)
        .task(id: session.currentTeamId) {
            if creation?.team.id != session.currentTeamId { creation = nil }
            expandedId = nil
            loading = true
            let result = await session.browsePublicChannels()
            guard !Task.isCancelled else { return }
            channels = result
            loading = false
        }
    }

    private var browser: some View {
        let session = workspace.session
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Browse Channels").scaledFont(17, weight: .bold)
                Spacer()
                if let team = session.currentTeam {
                    Button("New Channel…") { creation = ChannelCreationModel(team: team, session: session) }
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            SearchField(text: $filter, placeholder: "Search channels") {}
            if loading {
                ProgressView().frame(maxWidth: .infinity, minHeight: 200)
            } else {
                List(Self.filtered(channels, query: filter)) { channel in
                    BrowseChannelRow(channel: channel, joined: session.members[channel.id] != nil, expandedId: $expandedId) {
                        dismiss()
                        Task { await workspace.select(channelId: channel.id) }
                    } join: {
                        dismiss()
                        Task { await session.join(channel: channel) }
                    }
                }
                .scrollContentBackground(.hidden)
                .frame(minHeight: 320)
            }
        }
    }
}

struct BrowseChannelRow: View {
    let channel: Channel
    let joined: Bool
    @Binding var expandedId: String?
    let view: () -> Void
    let join: () -> Void

    var expanded: Bool { !joined && expandedId == channel.id }

    func select() {
        if joined {
            view()
        } else {
            expandedId = expanded ? nil : channel.id
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Button(action: select) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "globe").foregroundStyle(Theme.textSecondary).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(channel.displayName).scaledFont(13.5, weight: .semibold)
                        if expanded {
                            Text(verbatim: "~\(channel.name)").scaledFont(12).foregroundStyle(Theme.textSecondary)
                        }
                        if !channel.purpose.isEmpty {
                            Text(verbatim: channel.purpose).scaledFont(12).foregroundStyle(Theme.textSecondary)
                                .lineLimit(expanded ? nil : 2)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if !joined {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .scaledFont(10).foregroundStyle(Theme.textSecondary)
                    }
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help(joined ? "View channel" : expanded ? "Hide details" : "Show details")
            Button(joined ? "View" : "Join", action: joined ? view : join)
                .buttonStyle(.bordered)
        }
    }
}

@MainActor
struct GroupRecipients {
    private(set) var users: [User] = []

    var canOpen: Bool { users.count >= 2 }

    func contains(_ id: String) -> Bool { users.contains { $0.id == id } }

    func canToggle(_ user: User) -> Bool {
        contains(user.id) || (!user.isDeactivated && !user.id.isEmpty && users.count < ServerSession.groupRecipientLimit)
    }

    mutating func toggle(_ user: User) {
        if contains(user.id) {
            users.removeAll { $0.id == user.id }
        } else if canToggle(user) {
            users.append(user)
        }
    }
}

struct DirectMessageSheet: View {
    let workspace: Workspace
    @State private var query = ""
    @State private var users: [User] = []
    @State private var group = false
    @State private var opening: Task<Void, Never>?
    @State private var recipients = GroupRecipients()
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let session = workspace.session
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Conversation", selection: $group) {
                    Text("Direct Message").tag(false)
                    Text("Group Message").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .disabled(opening != nil)
                .onChange(of: group) { error = nil }
                Spacer()
                Button("Cancel") { opening?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
            }
            if group {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(recipients.users) { user in
                            Button { recipients.toggle(user) } label: {
                                Label("@\(user.username)", systemImage: "xmark.circle")
                            }
                            .help("Remove @\(user.username)")
                        }
                    }
                }
                .frame(height: 28)
                .disabled(opening != nil)
            }
            SearchField(text: $query, placeholder: "Search people") {}
            List(users) { user in
                Button {
                    if group {
                        recipients.toggle(user)
                        error = nil
                    } else {
                        dismiss()
                        Task { await session.openDirect(userId: user.id) }
                    }
                } label: {
                    HStack(spacing: 10) {
                        if group {
                            Image(systemName: recipients.contains(user.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(recipients.contains(user.id) ? Theme.link : Theme.textSecondary)
                        }
                        Avatar(url: session.client.profileImageURL(userId: user.id, lastPictureUpdate: user.lastPictureUpdate), client: session.client, name: user.username, size: 28, status: session.statuses[user.id])
                        VStack(alignment: .leading, spacing: 1) {
                            Text("@\(user.username)").scaledFont(13.5, weight: .semibold)
                            if !user.fullName.isEmpty {
                                Text(user.fullName).scaledFont(12).foregroundStyle(Theme.textSecondary)
                            }
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(opening != nil || (group && !recipients.canToggle(user)))
            }
            .scrollContentBackground(.hidden)
            if group {
                if let error { Text(error).foregroundStyle(Theme.warning).lineLimit(2) }
                HStack {
                    Text("Choose 2 to \(ServerSession.groupRecipientLimit) people")
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Button("Open Group") {
                        let ids = recipients.users.map(\.id)
                        opening = Task {
                            defer { opening = nil }
                            if await session.openGroup(recipientIds: ids) {
                                dismiss()
                            } else {
                                error = session.lastError ?? "Could not open this group."
                            }
                        }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!recipients.canOpen || opening != nil)
                }
            }
        }
        .padding(18)
        .frame(width: 480, height: 480)
        .onDisappear { opening?.cancel() }
        .background(Theme.content)
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(query.isEmpty ? 0 : 150))
            guard !Task.isCancelled else { return }
            let found = await session.autocompleteUsers(query, channelId: nil)
            guard !Task.isCancelled else { return }
            users = found.filter { !$0.isDeactivated && $0.id != session.myId }
        }
    }
}
