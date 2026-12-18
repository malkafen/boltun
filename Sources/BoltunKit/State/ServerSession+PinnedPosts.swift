import Foundation

extension ServerSession {
    private static let pinnedPostsLimit = 200

    public func loadPinnedPosts(channelId: String) async throws -> [String] {
        let generation = lifecycleGeneration
        let cacheID = client.cacheID
        let revision = pinRevisions[channelId]
        do {
            let list = try await client.pinnedPosts(channelId: channelId)
            try checkLifecycle(generation)
            guard client.cacheID == cacheID, currentChannelId == channelId, revision == pinRevisions[channelId] else {
                throw CancellationError()
            }
            var pins = PostList()
            for id in list.order {
                guard let post = list.posts[id], post.id == id, post.channelId == channelId,
                      post.isPinned, !post.isDeleted, !deletedPostIds.contains(id),
                      !deletedPostIds.contains(post.rootId) else { continue }
                if let cached = posts[id], cached.updateAt >= post.updateAt, cached.isPinned {
                    pins.posts[id] = cached
                } else {
                    pins.posts[id] = post
                }
            }
            let ordered = pins.posts.values.sorted { ($0.createAt, $0.id) > ($1.createAt, $1.id) }
            if list.order.count < Self.pinnedPostsLimit {
                let stale = posts.values.filter {
                    $0.channelId == channelId && $0.isPinned && pins.posts[$0.id] == nil && !pendingPins.contains($0.id)
                }
                for post in stale { posts[post.id]?.isPinned = false }
            }
            ingest(pins)
            return ordered.map(\.id)
        } catch {
            try checkLifecycle(generation)
            guard client.cacheID == cacheID else { throw CancellationError() }
            report(error, silently: true)
            throw error
        }
    }

    public func setPinned(postId: String, pinned: Bool) async {
        guard let post = posts[postId], !post.isDeleted, !pendingPostIds.contains(postId),
              pinned != post.isPinned, pendingPins.insert(postId).inserted else { return }
        let generation = lifecycleGeneration
        let cacheID = client.cacheID
        defer { pendingPins.remove(postId) }
        do {
            try await client.pinPost(id: postId, pinned: pinned)
            guard lifecycleGeneration == generation, client.cacheID == cacheID, let latest = posts[postId],
                  latest.updateAt == post.updateAt, latest.isPinned != pinned else { return }
            posts[postId]?.isPinned = pinned
            pinRevisions[post.channelId, default: 0] += 1
        } catch {
            if lifecycleGeneration == generation, client.cacheID == cacheID { report(error) }
        }
    }
}
