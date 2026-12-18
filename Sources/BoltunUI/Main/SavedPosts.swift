import BoltunKit
import SwiftUI

extension Workspace {
    func toggleSavedPosts() {
        let opening = rightPane != .savedPosts
        closeRightPane()
        if opening { rightPane = .savedPosts }
    }
}

struct SavePostButton: View {
    let session: ServerSession
    let postId: String

    var body: some View {
        let saved = session.savedPostIds.contains(postId)
        let title = saved ? "Remove from Saved" : "Save for Later"
        IconButton(systemName: saved ? "bookmark.fill" : "bookmark", help: title, tint: saved ? Theme.link : Theme.textSecondary) {
            Task { await session.setSaved(postId: postId, saved: !saved) }
        }
        .accessibilityLabel(title)
        .disabled(session.isSavingPost(postId))
    }
}

@MainActor
@Observable
final class SavedPostsModel {
    private(set) var ids: [String] = []
    private(set) var isLoading = false
    private(set) var failed = false
    private(set) var nextPage = 0
    private var revision = 0
    private let pageSize: Int

    init(pageSize: Int = 60) {
        self.pageSize = pageSize
    }

    func posts(in session: ServerSession) -> [Post] {
        ids.compactMap { id in
            guard session.savedPostIds.contains(id), let post = session.posts[id], session.canSavePost(post) else { return nil }
            return post
        }
    }

    func hasMore(in session: ServerSession) -> Bool {
        nextPage * pageSize < session.savedPostIds.count
    }

    func reload(in session: ServerSession) async {
        revision += 1
        ids = []
        nextPage = 0
        isLoading = false
        failed = false
        await loadMore(in: session)
    }

    func loadMore(in session: ServerSession) async {
        guard !isLoading, hasMore(in: session) else { return }
        let request = revision
        isLoading = true
        failed = false
        let page = await session.savedPosts(page: nextPage, perPage: pageSize)
        guard request == revision else { return }
        isLoading = false
        guard let page else {
            failed = true
            return
        }
        var seen = Set(ids)
        ids.append(contentsOf: page.filter { seen.insert($0).inserted })
        nextPage += 1
    }
}

struct SavedPostsPane: View {
    let workspace: Workspace
    @State private var model = SavedPostsModel()

    var body: some View {
        let session = workspace.session
        let posts = model.posts(in: session)
        VStack(spacing: 0) {
            PaneHeader(title: "Saved Messages", onClose: workspace.closeRightPane)
            if posts.isEmpty && !model.hasMore(in: session) && !model.isLoading {
                ContentUnavailableView("No saved messages", systemImage: "bookmark", description: Text("Choose Save for Later on a message to find it here."))
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(posts) { post in
                            HStack(alignment: .top, spacing: 0) {
                                SearchResultRow(workspace: workspace, post: post)
                                SavePostButton(session: session, postId: post.id)
                                    .padding([.top, .trailing], 6)
                            }
                        }
                        if model.isLoading {
                            ProgressView().controlSize(.small).padding()
                        } else if model.hasMore(in: session) {
                            Button(model.failed ? "Retry" : "Load More") {
                                Task { await model.loadMore(in: session) }
                            }
                            .padding()
                        }
                    }
                }
            }
        }
        .task(id: session.savedPostIds) { await model.reload(in: session) }
    }
}
