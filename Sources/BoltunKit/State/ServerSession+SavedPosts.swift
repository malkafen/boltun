import Foundation

extension ServerSession {
    public func canSavePost(_ post: Post) -> Bool {
        !myId.isEmpty && !post.id.isEmpty && !post.isSystemMessage && !post.isDeleted && !post.isBurnOnRead
            && !isPending(postId: post.id) && !deletedPostIds.contains(post.id) && !deletedPostIds.contains(post.rootId)
    }

    public func isSavingPost(_ postId: String) -> Bool {
        savedPostRequests[postId] != nil
    }

    public func setSaved(postId: String, saved: Bool) async {
        guard let post = posts[postId], canSavePost(post), savedPostIds.contains(postId) != saved,
              !isSavingPost(postId) else { return }
        let cacheID = client.cacheID
        let request = UUID()
        savedPostRequests[postId] = request
        defer { if savedPostRequests[postId] == request { savedPostRequests[postId] = nil } }
        let preference = Preference(userId: myId, category: PreferenceCategory.flaggedPost, name: postId, value: "true")
        do {
            if saved {
                try await client.savePreferences(userId: myId, [preference])
                guard client.cacheID == cacheID, savedPostRequests[postId] == request else { return }
                applyPreferences([preference])
            } else {
                try await client.deletePreferences(userId: myId, [preference])
                guard client.cacheID == cacheID, savedPostRequests[postId] == request else { return }
                preferences.removeAll { $0.category == preference.category && $0.name == postId }
            }
        } catch {
            guard client.cacheID == cacheID, savedPostRequests[postId] == request else { return }
            report(error)
        }
    }

    public func savedPosts(page: Int, perPage: Int) async -> [String]? {
        guard !myId.isEmpty else { return nil }
        let generation = lifecycleGeneration
        let cacheID = client.cacheID
        func checkRequest() throws {
            try checkLifecycle(generation)
            guard client.cacheID == cacheID else { throw CancellationError() }
        }
        do {
            let list = try await client.flaggedPosts(userId: myId, page: page, perPage: perPage)
            try checkRequest()
            let found = list.orderedPosts.filter { canSavePost($0) && savedPostIds.contains($0.id) }
            for post in found { store(post) }
            await ensureUsers(found.map(\.userId))
            try checkRequest()
            await ensureChannels(found.map(\.channelId))
            try checkRequest()
            return found.map(\.id)
        } catch {
            guard generation == lifecycleGeneration, client.cacheID == cacheID else { return nil }
            report(error)
            return nil
        }
    }
}
