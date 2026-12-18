import Foundation
import Testing
@testable import BoltunKit

@MainActor
@Suite struct ManualUnreadTests {
    @Test(arguments: [false, true])
    func readOnAnotherDeviceRestoresAutomaticViewing(multiple: Bool) async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        session.apply(Fixtures.wsEvent("post_unread", data: [
            "msg_count": 2, "msg_count_root": 2, "last_viewed_at": 299, "post_id": "p3",
        ], channel: "c-town", user: "me1"))
        #expect(session.isManuallyUnread(channelId: "c-town"))
        #expect(session.timelines["c-town"]?.lastViewedAtOnOpen == 299)
        await session.markCurrentChannelViewedIfUnread()
        #expect(server.viewedChannels == ["c-town"])
        if multiple {
            session.apply(Fixtures.wsEvent("multiple_channels_viewed", data: ["channel_times": ["c-town": 500]], user: "me1"))
        } else {
            session.apply(Fixtures.wsEvent("channel_viewed", data: ["channel_id": "c-town"], user: "me1"))
        }
        #expect(!session.isManuallyUnread(channelId: "c-town"))
        session.apply(Fixtures.posted(Fixtures.post("p9", channel: "c-town", user: "u2", message: "new", createAt: 900)))
        #expect(await eventually { server.viewedChannels == ["c-town", "c-town"] })
    }

    @Test func readWhileRequestPendingWins() async {
        let server = MockServer()
        let gate = Gate()
        let endpoint = "users/me1/posts/p4/set_unread"
        server.hold("POST", endpoint, gate: gate) { _ in
            .object(["channel_id": "c-town", "last_viewed_at": 399, "msg_count": 3])
        }
        let session = await server.startedSession()
        defer { session.stop() }
        let task = Task { await session.markUnread(postId: "p4") }
        #expect(await eventually { server.transport.count("POST", endpoint) == 1 })
        await session.markViewed(channelId: "c-town")
        session.apply(Fixtures.wsEvent("post_unread", data: ["post_id": "p4", "last_viewed_at": 399], channel: "c-town"))
        #expect(!session.isManuallyUnread(channelId: "c-town"))
        await gate.open()
        await task.value
        #expect(!session.isManuallyUnread(channelId: "c-town"))
        #expect(session.unread(channelId: "c-town") == .none)
    }

    @Test func leavingDoesNotMarkThePreviousChannelRead() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        session.apply(Fixtures.wsEvent("post_unread", data: ["msg_count": 3, "last_viewed_at": 399], channel: "c-town"))
        await session.selectChannel("c-dev")
        let body = server.transport.last("POST", "channels/members/me/view")?.jsonObject
        #expect(body?["channel_id"] as? String == "c-dev")
        #expect(body?["prev_channel_id"] as? String == "")
        #expect(session.isManuallyUnread(channelId: "c-town"))
    }

    @Test func onlyVisiblePersistentMessagesCanStartChannelUnread() async throws {
        let session = await MockServer().startedSession()
        defer { session.stop() }
        var post = try #require(session.posts["p4"])
        #expect(session.canMarkUnread(post))
        post.rootId = "p3"
        #expect(session.canMarkUnread(post))
        session.collapsedThreads = true
        #expect(!session.canMarkUnread(post))
        post.rootId = ""
        post.deleteAt = 100
        #expect(!session.canMarkUnread(post))
        post.deleteAt = 0
        post.type = "system_join_channel"
        #expect(!session.canMarkUnread(post))
    }
}
