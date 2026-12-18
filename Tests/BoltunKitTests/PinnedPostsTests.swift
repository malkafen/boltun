import Foundation
import Testing
@testable import BoltunKit

@Suite @MainActor struct PinnedPostsTests {
    let path = "channels/c-town/pinned"

    private func pin(_ id: String, at: Int64 = 1, channel: String = "c-town", root: String = "") -> [String: Any] {
        var post = Fixtures.post(id, channel: channel, user: "u3", message: "pinned", createAt: at, rootId: root)
        post["is_pinned"] = true
        return post
    }

    @Test func loadsNewestFirstWithoutChangingHistoryOrResurrectingDeletedReplies() async throws {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        let timeline = session.timelines["c-town"]?.postIds
        let member = session.members["c-town"]
        session.deletedPostIds = ["deleted", "root"]
        var list = Fixtures.postList([
            pin("a"), pin("b"), pin("reply", at: 2, root: "a"),
            pin("other", channel: "c-dev"), pin("deleted"), pin("orphan", root: "root"),
        ])
        list["order"] = ["a", "a", "reply", "b", "other", "deleted", "orphan", "missing"]
        server.transport.on("GET", path, object: list)
        let result = try await session.loadPinnedPosts(channelId: "c-town")
        #expect(result == ["reply", "b", "a"])
        #expect(session.posts["reply"]?.rootId == "a")
        #expect(session.posts["other"] == nil)
        #expect(session.posts["deleted"] == nil)
        #expect(session.posts["orphan"] == nil)
        #expect(session.timelines["c-town"]?.postIds == timeline)
        #expect(session.members["c-town"] == member)
        #expect(await eventually { session.users["u3"] != nil })
    }

    @Test func refreshClearsMissedUnpinsOnlyForCompleteListsAndIdlePosts() async throws {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        session.posts["p4"]?.isPinned = true
        session.posts["p5"]?.isPinned = true
        session.pendingPins.insert("p4")
        session.posts["other"] = Post(id: "other", isPinned: true, userId: "u3", channelId: "c-dev", message: "Other")
        server.transport.on("GET", path, object: Fixtures.postList((1...200).map { pin("new-\($0)", at: Int64(1000 + $0)) }))
        #expect(try await session.loadPinnedPosts(channelId: "c-town").count == 200)
        #expect(session.posts["p5"]?.isPinned == true)
        server.transport.on("GET", path, object: Fixtures.postList([]))
        #expect(try await session.loadPinnedPosts(channelId: "c-town").isEmpty)
        #expect(session.posts["p5"]?.isPinned == false)
        #expect(session.posts["p4"]?.isPinned == true)
        #expect(session.posts["other"]?.isPinned == true)
    }

    @Test func failedLoadCanRetryWithoutSettingAGlobalError() async throws {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        server.transport.on("GET", path, .error(403, message: "Forbidden"))
        await #expect(throws: APIError.self) { try await session.loadPinnedPosts(channelId: "c-town") }
        #expect(session.lastError == nil)
        server.transport.on("GET", path, object: Fixtures.postList([]))
        #expect(try await session.loadPinnedPosts(channelId: "c-town").isEmpty)
    }

    @Test(arguments: ["switch", "unpin", "stop", "edit", "account"])
    func discardsStaleResponses(_ action: String) async throws {
        let server = MockServer()
        let gate = Gate()
        let response = FakeResponse.object(Fixtures.postList([pin("p5", at: 500), pin("extra")]))
        server.transport.on("GET", path) { _ in
            await gate.wait()
            return response
        }
        let session = await server.startedSession()
        defer { session.stop() }
        session.posts["p5"]?.isPinned = true
        let task = Task { try await session.loadPinnedPosts(channelId: "c-town") }
        #expect(await eventually { server.transport.count("GET", path) == 1 })
        switch action {
        case "switch":
            await session.selectChannel("c-dev")
        case "account":
            session.updateToken("new")
        case "stop":
            session.stop()
        case "unpin":
            server.transport.on("POST", "posts/p5/unpin", .ok)
            await session.setPinned(postId: "p5", pinned: false)
        default:
            let post = Fixtures.post("p5", channel: "c-town", user: "me1", message: "new", createAt: 500, updateAt: 600)
            session.apply(Fixtures.wsEvent("post_edited", data: ["post": Fixtures.json(post)], channel: "c-town"))
        }
        await gate.open()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(session.posts["extra"] == nil)
        if action == "edit" || action == "unpin" {
            #expect(session.posts["p5"]?.isPinned == false)
        }
    }

    @Test func doubleClickAndLateAcknowledgementDoNotOverwriteNewerEvents() async {
        let server = MockServer()
        let gate = Gate()
        server.transport.on("POST", "posts/p5/pin") { _ in
            await gate.wait()
            return .ok
        }
        let session = await server.startedSession()
        defer { session.stop() }
        let first = Task { await session.setPinned(postId: "p5", pinned: true) }
        #expect(await eventually { server.transport.count("POST", "posts/p5/pin") == 1 })
        #expect(session.pendingPins.contains("p5"))
        await session.setPinned(postId: "p5", pinned: true)
        #expect(server.transport.count("POST", "posts/p5/pin") == 1)
        session.apply(Fixtures.wsEvent("post_edited", data: ["post": Fixtures.json(pin("p5", at: 600))], channel: "c-town"))
        let unpinned = Fixtures.post("p5", channel: "c-town", user: "me1", message: "latest", createAt: 500, updateAt: 700)
        session.apply(Fixtures.wsEvent("post_edited", data: ["post": Fixtures.json(unpinned)], channel: "c-town"))
        await gate.open()
        await first.value
        #expect(session.pendingPins.isEmpty)
        #expect(session.posts["p5"]?.isPinned == false)
        #expect(session.pinRevisions["c-town"] == 2)
    }

    @Test func skipsUnknownPendingDeletedAndUnchangedPosts() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        session.pendingPostIds.insert("p5")
        session.posts["p4"]?.deleteAt = 1
        for id in ["unknown", "p5", "p4"] {
            await session.setPinned(postId: id, pinned: true)
            #expect(server.transport.count("POST", "posts/\(id)/pin") == 0)
        }
        await session.setPinned(postId: "p3", pinned: false)
        #expect(server.transport.count("POST", "posts/p3/unpin") == 0)
    }
}
