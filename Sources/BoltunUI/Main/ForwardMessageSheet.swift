import BoltunKit
import SwiftUI

@MainActor @Observable
final class ForwardMessage: Identifiable {
    let id = UUID()
    private let session: ServerSession
    private let account: UUID
    private let teamId: String?
    private let postId: String
    private let channelId: String
    let restricted: Bool
    var query = ""
    var destinationId: String?
    var comment = ""
    private(set) var sending = false
    private(set) var error: String?

    init?(session: ServerSession, postId: String) {
        guard let post = session.posts[postId], session.canForwardPost(post) else { return nil }
        self.session = session
        self.postId = postId
        account = session.client.cacheID
        teamId = session.currentTeamId
        channelId = post.channelId
        restricted = session.channels[post.channelId]?.type != .open
        destinationId = restricted ? post.channelId : nil
    }

    var source: Post? {
        guard session.client.cacheID == account, teamId == session.currentTeamId,
              let post = session.posts[postId], post.channelId == channelId, session.canForwardPost(post),
              restricted == (session.channels[channelId]?.type != .open) else { return nil }
        return post
    }

    func destinations(in workspace: Workspace) -> [QuickSwitchItem] {
        guard workspace.session === session, source != nil else { return [] }
        let available = workspace.quickSwitchItems().filter { item in
            guard let channel = session.channels[item.id], !restricted || channel.id == channelId else { return false }
            return session.canForwardTo(channel)
        }
        return QuickSwitcher.results(available, query: query, limit: available.count)
    }

    var validation: String? {
        guard source != nil else { return "This message is no longer available." }
        guard let text = session.forwardedText(postId: postId, comment: comment) else { return "Comments cannot start with a slash." }
        guard text.unicodeScalars.count <= session.config.maxPostSize else { return "The comment and link are too long." }
        if let destinationId {
            guard let channel = session.channels[destinationId], session.canForwardTo(channel),
                  !restricted || destinationId == channelId else { return "Choose an available destination." }
        }
        return nil
    }

    func submit() async -> Bool {
        guard !sending, validation == nil, let destinationId else { return false }
        sending = true
        error = nil
        do {
            try await session.forwardPost(postId: postId, to: destinationId, comment: comment)
            return true
        } catch {
            sending = false
            if !APIError.isCancellation(error), source != nil { self.error = error.localizedDescription }
            return false
        }
    }
}

struct ForwardMessageSheet: View {
    let workspace: Workspace
    @Bindable var message: ForwardMessage
    @Environment(\.dismiss) private var dismiss
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Forward message").scaledFont(18, weight: .bold)
            if let post = message.source, let channel = workspace.session.channels[post.channelId] {
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(workspace.session.displayName(for: post)) · \(workspace.session.displayName(channel: channel))")
                        .scaledFont(13, weight: .semibold).lineLimit(1)
                    Text(verbatim: post.message).scaledFont(13).lineLimit(3)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.popover, in: RoundedRectangle(cornerRadius: 8))
                if message.restricted {
                    Text("You can only forward this link within the original conversation.")
                        .scaledFont(13).foregroundStyle(Theme.textSecondary)
                } else {
                    TextField("Find a channel or conversation", text: $message.query)
                        .onChange(of: message.query) { message.destinationId = nil }
                    let items = message.destinations(in: workspace)
                    List(items, selection: $message.destinationId) { item in
                        QuickSwitchRow(item: item, selected: false).tag(item.id)
                    }
                    .overlay { if items.isEmpty { Text("No matching conversations") } }
                    .frame(height: 180)
                }
                TextField("Add a comment (optional)", text: $message.comment, axis: .vertical)
                    .lineLimit(2...5)
            }
            if let issue = message.validation ?? message.error {
                Text(issue).scaledFont(13).foregroundStyle(.red).lineLimit(3)
            }
            HStack {
                if message.sending { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Forward") {
                    task = Task {
                        if await message.submit(), !Task.isCancelled { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(message.destinationId == nil || message.validation != nil)
            }
        }
        .disabled(message.sending)
        .interactiveDismissDisabled(message.sending)
        .onDisappear { task?.cancel() }
        .padding(20)
        .frame(width: 480)
        .background(Theme.content)
        .foregroundStyle(Theme.textPrimary)
    }
}
