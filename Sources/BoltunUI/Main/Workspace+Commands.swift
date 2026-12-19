import BoltunKit
import Foundation

struct ScrollRequest: Equatable {
    enum Target: Equatable {
        case top
        case bottom
        case post(String)
        case newMessages
    }

    var channelId: String
    var target: Target
    var sequence: Int
}

struct ScrollReport: Equatable, Codable, Sendable {
    var channelId = ""
    var distanceFromTop: Double = 0
    var distanceFromBottom: Double = 0
    var contentHeight: Double = 0
    var containerHeight: Double = 0
    var loadOlderRequests = 0
    var initialTarget = ""
    var positioned = false
    var newMessagesLineTop: Double?
}

extension Workspace {
    func perform(_ command: AppCommand, router: AppRouter?) async {
        switch command {
        case .focusQuickSwitcher:
            if showQuickSwitcher { showQuickSwitcher = false } else { openQuickSwitcher() }
        case .focusSearch:
            searchFocusRequest += 1
        case .focusComposer:
            focusComposer()
        case .toggleThreadPane:
            toggleRightPane()
        case .openThread, .highlightPost:
            await consumePendingRoute(router)
        case .toggleSidebar:
            break
        }
    }

    func consumePendingRoute(_ router: AppRouter?) async {
        guard let router, router.model.selectedSession === session else { return }
        let postId = router.consumePendingPostId()
        let sequence = postId.map { _ in beginScroll() }
        if let rootId = router.consumePendingThreadRootId() {
            await openThread(rootId: rootId)
        }
        if let postId { await highlight(postId: postId, sequence: sequence) }
    }

    func openQuickSwitcher(query: String = "") {
        quickSwitcherQuery = query
        showQuickSwitcher = true
    }

    func focusComposer() {
        guard let channelId = session.currentChannelId else { return }
        composer(for: ComposerTarget(channelId: channelId)).requestFocus()
    }

    func toggleRightPane() {
        if rightPane != nil {
            closeRightPane()
        } else if let rootId = lastThreadRootId, session.posts[rootId] != nil {
            Task { await openThread(rootId: rootId) }
        } else {
            rightPane = .search
        }
    }

    func beginScroll() -> Int {
        scrollSequence += 1
        return scrollSequence
    }

    func requestScroll(_ target: ScrollRequest.Target, channelId: String? = nil) {
        guard let channelId = channelId ?? session.currentChannelId else { return }
        scrollRequest = ScrollRequest(channelId: channelId, target: target, sequence: beginScroll())
    }

    func highlight(postId: String, sequence: Int? = nil, fallbackToThread: Bool = false) async {
        guard let post = session.posts[postId], session.currentChannelId == post.channelId else { return }
        let sequence = sequence ?? beginScroll()
        guard !Task.isCancelled, sequence == scrollSequence else { return }
        let originalPane = rightPane
        let inThread = session.collapsedThreads && post.isReply
        if inThread && threadRootId != post.rootId { await openThread(rootId: post.rootId) }
        let target = inThread ? session.posts[post.rootId] ?? post : post
        await reveal(target, sequence: sequence)
        guard !Task.isCancelled, sequence == scrollSequence, session.currentChannelId == post.channelId,
              !inThread || threadRootId == post.rootId else { return }
        if fallbackToThread && session.timelines[post.channelId]?.postIds.contains(target.id) != true {
            if !inThread {
                guard rightPane == originalPane, session.posts[postId] != nil else { return }
                await openThread(rootId: post.threadId)
                guard !Task.isCancelled, sequence == scrollSequence, session.currentChannelId == post.channelId,
                      threadRootId == post.threadId else { return }
            }
            guard session.threads[post.threadId]?.postIds.contains(postId) == true else { return }
        } else {
            scrollRequest = ScrollRequest(channelId: post.channelId, target: .post(target.id), sequence: sequence)
        }
        highlightedPostId = postId
        highlightTask?.cancel()
        let duration = highlightDuration
        highlightTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled, let self, self.highlightedPostId == postId else { return }
            self.highlightedPostId = nil
        }
    }

    func reveal(_ post: Post, sequence: Int, maxPages: Int = 20) async {
        var pages = 0
        var waits = 0
        while !Task.isCancelled, session.currentChannelId == post.channelId, sequence == scrollSequence,
              pages < maxPages, waits < 100, let timeline = session.timelines[post.channelId], timeline.loaded,
              !timeline.postIds.contains(post.id), timeline.hasMoreOlder {
            if timeline.isLoading {
                waits += 1
                try? await Task.sleep(for: .milliseconds(50))
                continue
            }
            await session.loadOlder(channelId: post.channelId)
            pages += 1
        }
    }
}
