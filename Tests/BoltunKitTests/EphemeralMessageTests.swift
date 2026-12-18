import Testing
@testable import BoltunKit

@MainActor @Suite struct EphemeralMessageTests {
    func event(_ name: String, id: String = "reply", message: String = "private", user: String = "me1", at: Int64 = 10) -> WebSocketEvent {
        let post = Fixtures.post(id, channel: "c-town", user: "me1", message: message, createAt: at, type: "system_ephemeral")
        return Fixtures.wsEvent(name, data: ["post": Fixtures.json(post)], channel: "c-town", user: user)
    }

    @Test func privateRepliesBypassHistoryNotificationsAndUnreadCounts() async {
        let session = await MockServer().startedSession()
        defer { session.stop() }
        let channel = session.channels["c-town"]
        let member = session.members["c-town"]
        session.onNotification = { _ in Issue.record("Unexpected notification") }
        session.apply(event("ephemeral_message", user: "other"))
        #expect(session.ephemeralPosts.isEmpty)
        session.apply(event("ephemeral_message"))
        session.apply(event("ephemeral_message"))
        #expect(session.ephemeralPosts.map(\.message) == ["private"])
        session.apply(event("post_edited", message: "updated", at: 12))
        session.apply(event("post_edited", message: "older", at: 11))
        #expect(session.ephemeralPosts.map(\.message) == ["updated"])
        #expect(session.posts["reply"] == nil)
        #expect(session.channels["c-town"] == channel)
        #expect(session.members["c-town"] == member)
        session.apply(event("post_deleted"))
        session.apply(event("post_edited", message: "late", at: 13))
        #expect(session.ephemeralPosts.isEmpty)
        #expect(!session.deletedPostIds.contains("reply"))
        #expect(session.posts["reply"] == nil)
    }

    @Test func reminderConfirmationsDoNotCoverCommandResponses() async {
        let session = await MockServer().startedSession()
        defer { session.stop() }
        session.apply(event("ephemeral_message"))
        var post = Fixtures.post("reminder", channel: "c-town", user: "me1", message: "ack", createAt: 20, type: "system_ephemeral")
        post["props"] = ["type": "reminder", "target_time": 200] as [String: Any]
        session.apply(Fixtures.wsEvent("ephemeral_message", data: ["post": Fixtures.json(post)], channel: "c-town", user: "me1"))
        #expect(session.ephemeralPosts.map(\.id) == ["reply"])
    }

    @Test func activeSocketSuppliesTheOnlyCopyOfTheCommandResponse() async throws {
        let server = MockServer()
        server.transport.on("POST", "commands/execute", object: ["response_type": "ephemeral", "text": "private"])
        let session = await server.startedSession()
        defer { session.stop() }
        #expect(await eventually { server.connector.socket(0) != nil })
        let socket = try #require(server.connector.socket(0))
        socket.push(Fixtures.hello("connection"))
        let post = Fixtures.post("reply", channel: "c-town", user: "me1", message: "private", createAt: 12, type: "system_ephemeral")
        socket.push(Fixtures.event("ephemeral_message", data: ["post": Fixtures.json(post)], channel: "c-town", user: "me1"))
        #expect(await eventually { session.ephemeralPosts.count == 1 })
        #expect(await session.executeCommand("/help", channelId: "c-town", teamId: "t1", rootId: ""))
        #expect(session.ephemeralPosts.map(\.id) == ["reply"])
    }

    @Test func privateRepliesAreBoundedAndClearedOnLeave() async {
        let session = await MockServer().startedSession()
        defer { session.stop() }
        for i in 0..<40 { session.apply(event("ephemeral_message", id: "r\(i)")) }
        #expect(session.ephemeralPosts.count == 32)
        #expect(session.ephemeralPosts.first?.id == "r8")
        session.removeChannelMembership("c-town")
        session.apply(event("ephemeral_message"))
        #expect(session.ephemeralPosts.isEmpty)
    }
}
