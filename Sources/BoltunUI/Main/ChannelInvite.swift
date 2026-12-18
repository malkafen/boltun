import BoltunKit
import SwiftUI

@MainActor @Observable
final class ChannelInvite: Identifiable {
    let workspace: Workspace
    let channel: Channel
    private let account: UUID
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            selection = nil
            results = []
            error = nil
            searching = !term.isEmpty
        }
    }
    var selection: String?
    private(set) var results: [User] = []
    private(set) var searching = false
    private(set) var adding = false
    private(set) var error: String?

    init(workspace: Workspace, channel: Channel) {
        self.workspace = workspace
        self.channel = channel
        self.account = workspace.session.client.cacheID
    }

    var available: Bool {
        workspace.session.client.cacheID == account && workspace.session.canAddMembers(to: channel)
    }

    var term: String {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.hasPrefix("@") ? String(text.dropFirst()) : text
    }

    var selected: User? {
        results.first { $0.id == selection }
    }

    func search() async {
        let text = query
        guard available, !term.isEmpty, !adding else { return }
        searching = true
        error = nil
        do {
            let users = try await workspace.session.findInvitees(in: channel, term: term)
            guard !Task.isCancelled, available, query == text else { return }
            results = users
        } catch {
            guard !Task.isCancelled, available, query == text else { return }
            self.error = message(for: error, adding: false)
        }
        searching = false
    }

    func add() async -> Bool {
        guard available, let user = selected, !adding, !searching else { return false }
        adding = true
        defer { adding = false }
        error = nil
        do {
            try await workspace.session.addMember(user, to: channel)
            if workspace.membersPanel?.channelId == channel.id {
                workspace.membersPanel?.memberAdded(user.id)
            }
            selection = nil
            results = []
            Task { [workspace, account, channel] in
                guard workspace.session.client.cacheID == account else { return }
                await workspace.refreshMemberCount(channelId: channel.id)
            }
            return true
        } catch {
            self.error = message(for: error, adding: true)
            return false
        }
    }

    private func message(for error: Error, adding: Bool) -> String {
        switch APIError.wrap(error) {
        case .unauthorized: return "Sign in again to manage channel members."
        case .server(status: 403, body: _):
            return adding ? "You don’t have permission to add this member." : "You don’t have permission to search this team."
        case .server(status: 409, body: _): return "This person is already a member."
        default: return adding ? "Couldn’t confirm the addition. Check the member list." : "Couldn’t search the team. Try again."
        }
    }
}

struct ChannelInviteSheet: View {
    @Bindable var invite: ChannelInvite
    @Environment(\.dismiss) private var dismiss
    @State private var focusRequest = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if invite.available {
                Label("Add a member to \(invite.channel.displayName)", systemImage: invite.channel.type == .private ? "lock" : "globe")
                    .font(.headline)
                    .lineLimit(2)
                if invite.channel.type == .private {
                    Text("New members can read the history of this private channel.")
                        .foregroundStyle(Theme.textSecondary)
                }
                SearchField(text: $invite.query, placeholder: "Search this team by name or username", focusRequest: focusRequest) {}
                    .disabled(invite.adding)
                List(invite.results, selection: $invite.selection) { user in
                    HStack {
                        Text(verbatim: "@\(user.username)").fontWeight(.semibold)
                        if !user.fullName.isEmpty {
                            Text(verbatim: user.fullName).foregroundStyle(Theme.textSecondary)
                        }
                    }
                    .lineLimit(1)
                    .padding(.vertical, 4)
                    .tag(user.id)
                }
                .scrollContentBackground(.hidden)
                .disabled(invite.adding)
                .overlay {
                    if invite.searching {
                        ProgressView().controlSize(.small)
                    } else if !invite.term.isEmpty && invite.results.isEmpty && invite.error == nil && !invite.adding {
                        Text("No matching people outside this channel").foregroundStyle(Theme.textSecondary)
                    }
                }
                if let error = invite.error { Text(error).foregroundStyle(.red) }
            } else {
                ContentUnavailableView("Channel unavailable", systemImage: "lock")
            }
            HStack {
                if invite.adding { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(invite.adding)
                Button("Add Member") {
                    Task { if await invite.add() { dismiss() } }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!invite.available || invite.selected == nil || invite.adding || invite.searching)
            }
        }
        .padding(18)
        .frame(width: 460, height: 440)
        .background(Theme.content)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(invite.adding)
        .onAppear { focusRequest += 1 }
        .task(id: invite.query) {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            await invite.search()
        }
    }
}
