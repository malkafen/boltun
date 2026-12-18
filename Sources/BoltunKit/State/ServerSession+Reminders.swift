import Foundation

extension ServerSession {
    public func canSetReminder(for post: Post) -> Bool {
        !myId.isEmpty && !post.id.isEmpty && !post.isSystemMessage && !post.isDeleted && !post.isBurnOnRead &&
            !isPending(postId: post.id) && members[post.channelId] != nil
    }

    public func setReminder(postId: String, at date: Date) async -> Bool {
        guard !pendingReminderPostIds.contains(postId) else { return false }
        guard let post = posts[postId], canSetReminder(for: post) else {
            lastError = "This message is no longer available."
            return false
        }
        guard let seconds = Int64(exactly: date.timeIntervalSince1970.rounded(.down)),
              Double(seconds) > now().timeIntervalSince1970 else {
            lastError = "Choose a future reminder time."
            return false
        }

        let generation = lifecycleGeneration
        let account = client.cacheID
        pendingReminderPostIds.insert(postId)
        defer { pendingReminderPostIds.remove(postId) }
        clearError()
        do {
            try await client.setPostReminder(userId: myId, postId: postId, targetTime: seconds)
            guard generation == lifecycleGeneration, account == client.cacheID, let current = posts[postId] else { return false }
            return canSetReminder(for: current)
        } catch {
            guard generation == lifecycleGeneration, account == client.cacheID else { return false }
            report(error)
            return false
        }
    }
}
