import BoltunKit
import SwiftUI

struct PinnedPostsButton: View {
    let workspace: Workspace
    let channelId: String
    @State private var presented = false

    var body: some View {
        IconButton(systemName: presented ? "pin.fill" : "pin", help: "Pinned messages", size: 12) {
            presented.toggle()
        }
        .accessibilityLabel("Pinned messages")
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            PinnedPostsPopover(workspace: workspace, channelId: channelId) { presented = false }
                .id(workspace.session.client.cacheID)
        }
    }
}

struct PinnedPostsPopover: View {
    let workspace: Workspace
    let channelId: String
    let close: () -> Void
    @State private var ids: [String]?
    @State private var errorMessage: String?
    @State private var retry = 0

    private struct Refresh: Equatable {
        let revision: Int
        let retry: Int
        let connected: Bool
    }

    var body: some View {
        let session = workspace.session
        let refresh = Refresh(revision: session.pinRevisions[channelId] ?? 0, retry: retry, connected: session.connection == .connected)
        VStack(spacing: 0) {
            PaneHeader(title: "Pinned messages", onClose: close)
            Group {
                if let errorMessage {
                    VStack(spacing: 12) {
                        Text(errorMessage).multilineTextAlignment(.center).foregroundStyle(Theme.textSecondary)
                        Button("Retry") { retry += 1 }
                    }.padding()
                } else if let ids {
                    let posts = ids.compactMap { session.posts[$0] }.filter { $0.channelId == channelId && $0.isPinned && !$0.isDeleted }
                    if posts.isEmpty {
                        Text("No pinned messages").foregroundStyle(Theme.textSecondary)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(posts) { post in
                                    PinnedPostRow(workspace: workspace, post: post, close: close)
                                }
                            }
                        }
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 380, height: 360)
        .background(Theme.popover)
        .task(id: refresh) {
            errorMessage = nil
            do {
                ids = try await session.loadPinnedPosts(channelId: channelId)
            } catch {
                if !APIError.isCancellation(error) { errorMessage = APIError.wrap(error).localizedDescription }
            }
        }
    }
}

struct PinnedPostRow: View {
    let workspace: Workspace
    let post: Post
    let close: () -> Void
    @State private var hovering = false

    static func preview(_ post: Post) -> String {
        if post.isBurnOnRead { return "Burn-on-read message" }
        let text = TimelineBuilder.snippet(post.message, limit: 200)
        if !text.isEmpty { return text }
        return post.metadata.files.first?.name ?? (post.fileIds.isEmpty ? "Attachment" : "File")
    }

    var body: some View {
        let session = workspace.session
        HStack(spacing: 8) {
            Button {
                close()
                Task { await workspace.highlight(postId: post.id, fallbackToThread: true) }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(session.displayName(for: post)).scaledFont(13, weight: .semibold).lineLimit(1)
                        if post.isReply { Image(systemName: "arrowshape.turn.up.left").accessibilityLabel("Reply") }
                        Spacer()
                        Text(TimeFormatting.short(post.createAt.mattermostDate, now: workspace.now(), calendar: workspace.calendar))
                            .scaledFont(11).foregroundStyle(Theme.textSecondary)
                    }
                    Text(Self.preview(post)).scaledFont(13).lineLimit(3).multilineTextAlignment(.leading)
                }
                .foregroundStyle(Theme.textPrimary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Jump to message")
            IconButton(systemName: "pin.slash", help: "Unpin from Channel") {
                Task { await session.setPinned(postId: post.id, pinned: false) }
            }
            .accessibilityLabel("Unpin from Channel")
            .disabled(session.pendingPins.contains(post.id))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(hovering ? Theme.hover : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.separator).frame(height: 1) }
        .onHover { hovering = $0 }
    }
}
