import Foundation
import Testing
@testable import BoltunKit

@MainActor
@Suite struct HistoryCacheTests {
    @Test func switchingTrimsOldPagesAndPagingRestoresThem() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        session.inactivePostLimit = 3
        await session.loadOlder(channelId: "c-town")
        #expect(session.timelinePosts(channelId: "c-town").count == 5)
        await session.selectChannel("c-dev")
        #expect(session.timelines["c-town"]?.postIds == ["p3", "p4", "p5"])
        #expect(session.timelines["c-town"]?.hasMoreOlder == true)
        #expect(session.posts["p1"] == nil)
        #expect(session.deletedPostIds.isEmpty)
        await session.selectChannel("c-town")
        #expect(server.transport.last("GET", "channels/c-town/posts")?.query["since"] == "500")
        await session.loadOlder(channelId: "c-town")
        #expect(session.timelines["c-town"]?.postIds == ["p1", "p2", "p3", "p4", "p5"])
    }

    @Test func leastRecentlyVisitedChannelReloadsFromLatest() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        session.inactiveChannelLimit = 1
        await session.selectChannel("c-dev")
        await session.selectChannel("c-town")
        await session.selectChannel("c-dm")
        #expect(session.timelines["c-dev"] == nil)
        #expect(session.timelines["c-town"]?.loaded == true)
        await session.selectChannel("c-beta")
        #expect(session.timelines["c-town"] == nil)
        #expect(session.posts["p5"] == nil)
        await session.selectChannel("c-town")
        #expect(server.transport.last("GET", "channels/c-town/posts")?.query["page"] == "0")
        #expect(session.posts["p5"] != nil)
    }

    @Test func openThreadsSavedPostsAndPendingMessagesSurviveEviction() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        session.inactiveChannelLimit = 0
        session.threads["p3"] = ThreadState(rootId: "p3")
        session.threads["p3"]?.postIds = ["p3", "reply"]
        session.posts["reply"] = Post(id: "reply", userId: "u2", channelId: "c-town", rootId: "p3", message: "reply")
        session.preferences = [Preference(userId: "me1", category: PreferenceCategory.flaggedPost, name: "p4", value: "true")]
        session.addPending(Post(id: "pending", createAt: 600, userId: "me1", channelId: "c-town", message: "sending"))
        await session.selectChannel("c-dev")
        #expect(session.timelines["c-town"]?.postIds.contains("pending") == true)
        session.discardPending("pending")
        session.trimInactiveHistory()
        #expect(session.timelines["c-town"] == nil)
        #expect(session.threadPosts(rootId: "p3").map(\.id) == ["p3", "reply"])
        #expect(session.posts["p4"] != nil)
        #expect(session.posts["p5"] == nil)
    }

    @Test func backgroundTrafficDoesNotAccumulateForever() async {
        let session = await MockServer().startedSession()
        defer { session.stop() }
        for index in 1...600 {
            session.receive(post: Post(id: "d\(index)", createAt: Int64(index), userId: "u2", channelId: "c-dev", message: "entry"))
        }
        #expect(session.posts.count < 300)
        #expect(session.posts["d600"] != nil)
        #expect(session.posts["p5"] != nil)
        #expect(session.channels["c-dev"]?.totalMsgCount == 603)
    }

    @Test func loadingAnotherTeamReusesKnownStatuses() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        let count = server.transport.count("POST", "users/status/ids")
        await session.selectTeam("t2")
        #expect(server.transport.count("POST", "users/status/ids") == count)
        await session.refreshPresence()
        #expect(server.transport.count("POST", "users/status/ids") == count + 1)
    }

    @Test func presenceWindowCountsOnlyVisibleTimelinePosts() async {
        let session = await MockServer().startedSession()
        defer { session.stop() }
        session.collapsedThreads = true
        session.presenceRecentPostLimit = 1
        session.posts["p3"]?.userId = "old"
        session.posts["p4"]?.userId = "recent"
        session.posts["p5"]?.rootId = "p4"
        session.posts["p5"]?.userId = "reply"
        #expect(session.watchedUserIds == ["me1", "recent", "u2"])
    }

    @Test func evictedPostsDoNotDoubleCountWhenReplayed() async {
        let session = await MockServer().startedSession()
        defer { session.stop() }
        let event = Fixtures.posted(Fixtures.post("incoming", channel: "c-dev", user: "u2", message: "hello", createAt: 600), mentions: ["me1"])
        session.apply(event)
        session.trimInactiveHistory()
        #expect(session.posts["incoming"] == nil)
        session.apply(event)
        #expect(session.channels["c-dev"]?.totalMsgCount == 4)
        #expect(session.members["c-dev"]?.mentionCount == 2)
    }

    @Test func automaticViewsCoalesceBurstsAndCatchUpAfterAnInflightRequest() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        let gate = Gate()
        server.hold("POST", "channels/members/me/view", gate: gate) { _ in .ok }
        func post(_ index: Int) {
            session.apply(Fixtures.posted(Fixtures.post("incoming\(index)", channel: "c-town", user: "u2", message: "hello", createAt: Int64(600 + index))))
        }
        for index in 1...10 { post(index) }
        #expect(await eventually { server.viewedChannels.count >= 2 })
        for index in 11...20 { post(index) }
        await settle()
        #expect(server.viewedChannels.count == 2)
        await gate.open()
        #expect(await eventually { session.automaticViews.isEmpty })
        #expect(server.viewedChannels.count == 3)
        #expect(session.members["c-town"]?.msgCount == 25)
    }

    @Test func queuedAutomaticViewsRespectManualUnread() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        session.apply(Fixtures.posted(Fixtures.post("incoming", channel: "c-town", user: "u2", message: "new", createAt: 600)))
        session.manuallyUnread.insert("c-town")
        #expect(await eventually { session.automaticViews.isEmpty })
        #expect(server.viewedChannels.count == 1)
        #expect(session.isManuallyUnread(channelId: "c-town"))
    }
}
