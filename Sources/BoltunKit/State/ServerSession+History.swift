import Foundation

extension ServerSession {
    func visitHistory(_ channelId: String, leaving previous: String?) {
        recentChannels.removeAll { $0 == channelId }
        recentChannels.append(channelId)
        if recentChannels.count > inactiveChannelLimit + 1 { recentChannels.removeFirst() }
        let previousCount = previous.flatMap { timelines[$0]?.postIds.count } ?? 0
        if timelines.count > inactiveChannelLimit + 1 || previousCount > inactivePostLimit || posts.count >= nextHistorySweep {
            trimInactiveHistory()
        }
    }

    func trimInactiveHistory() {
        let recent = Set(recentChannels)
        var keep = pendingPostIds.union(pendingPins).union(pendingReminderPostIds).union(revealingPostIds)
        keep.formUnion(savedPostRequests.keys)
        keep.formUnion(searchResultIds)
        for thread in threads.values {
            keep.insert(thread.rootId)
            keep.formUnion(thread.postIds)
        }
        let sending = Set(pendingPostIds.compactMap { posts[$0]?.channelId })
        for id in Array(timelines.keys) {
            guard var timeline = timelines[id] else { continue }
            if id != currentChannelId, !timeline.isLoading, channelLoads[id] == nil, !sending.contains(id) {
                guard recent.contains(id) else {
                    timelines[id] = nil
                    continue
                }
                if timeline.postIds.count > inactivePostLimit {
                    timeline.postIds = Array(timeline.postIds.suffix(inactivePostLimit))
                    timeline.hasMoreOlder = true
                    timelines[id] = timeline
                }
            }
            keep.formUnion(timeline.postIds)
        }
        for post in posts.values where post.channelId == currentChannelId || post.isBurnOnRead || savedPostIds.contains(post.id) {
            keep.insert(post.id)
        }
        let roots = keep.compactMap { posts[$0]?.rootId.nonEmpty }
        keep.formUnion(roots)
        let discarded = posts.keys.filter { !keep.contains($0) }
        if recentlyEvictedPostIds.count + discarded.count > 1024 { recentlyEvictedPostIds.removeAll(keepingCapacity: true) }
        recentlyEvictedPostIds.formUnion(discarded.suffix(1024))
        if discarded.count > posts.count / 2 {
            posts = posts.filter { keep.contains($0.key) }
        } else {
            for id in discarded { posts[id] = nil }
        }
        nextHistorySweep = posts.count + 256
    }
}
