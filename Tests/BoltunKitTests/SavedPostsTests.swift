import Foundation
import Testing
@testable import BoltunKit

@MainActor
@Suite struct SavedPostsTests {
    let bookmark = ["user_id": "me1", "category": "flagged_post", "name": "p5", "value": "true"]

    @Test func saveAndRemoveUseMattermostPreferences() async {
        let server = MockServer()
        server.transport.on("PUT", "users/me1/preferences", .ok)
        server.transport.on("POST", "users/me1/preferences/delete", .ok)
        let session = await server.startedSession()
        defer { session.stop() }
        let original = session.preferences
        await session.setSaved(postId: "p5", saved: true)
        #expect(session.savedPostIds == ["p5"])
        #expect(server.transport.last("PUT", "users/me1/preferences")?.jsonBody as? [[String: String]] == [bookmark])
        await session.setSaved(postId: "p5", saved: true)
        #expect(server.transport.count("PUT", "users/me1/preferences") == 1)
        await session.setSaved(postId: "p5", saved: false)
        #expect(server.transport.last("POST", "users/me1/preferences/delete")?.jsonBody as? [[String: String]] == [bookmark])
        #expect(session.preferences == original)
        #expect(session.savedPostIds.isEmpty)
        #expect(!session.isSavingPost("p5"))
    }

    @Test func initialAndRealtimeUpdatesSurviveFailedWrites() async {
        let server = MockServer()
        server.transport.on("GET", "users/me/preferences", object: [bookmark])
        server.transport.on("POST", "users/me1/preferences/delete", .error(403, message: "Denied"))
        server.transport.on("PUT", "users/me1/preferences", .error(500, message: "Offline"))
        let session = await server.startedSession()
        defer { session.stop() }
        #expect(session.savedPostIds == ["p5"])
        await session.setSaved(postId: "p5", saved: false)
        #expect(session.savedPostIds == ["p5"])
        #expect(session.lastError?.contains("Denied") == true)
        let data = ["preferences": Fixtures.json([bookmark])]
        session.apply(Fixtures.wsEvent("preferences_deleted", data: data))
        #expect(session.savedPostIds.isEmpty)
        await session.setSaved(postId: "p5", saved: true)
        #expect(session.savedPostIds.isEmpty)
        #expect(session.lastError?.contains("Offline") == true)
        session.apply(Fixtures.wsEvent("preferences_changed", data: data))
        #expect(session.savedPostIds == ["p5"])
    }

    @Test func preventsDuplicateRequestsAndIgnoresResponsesAfterStop() async {
        let server = MockServer()
        let gate = Gate()
        server.transport.on("PUT", "users/me1/preferences") { _ in
            await gate.wait()
            return .ok
        }
        let session = await server.startedSession()
        let task = Task { await session.setSaved(postId: "p5", saved: true) }
        #expect(await eventually { server.transport.count("PUT", "users/me1/preferences") == 1 })
        #expect(session.isSavingPost("p5"))
        await session.setSaved(postId: "p5", saved: true)
        #expect(server.transport.count("PUT", "users/me1/preferences") == 1)
        session.stop()
        await gate.open()
        await task.value
        #expect(session.savedPostIds.isEmpty)
        #expect(!session.isSavingPost("p5"))
    }

    @Test func laterWebSocketRemovalWinsOverDelayedSaveResponse() async {
        let server = MockServer()
        let gate = Gate()
        server.transport.on("PUT", "users/me1/preferences") { _ in
            await gate.wait()
            return .ok
        }
        let session = await server.startedSession()
        defer { session.stop() }
        let task = Task { await session.setSaved(postId: "p5", saved: true) }
        #expect(await eventually { session.isSavingPost("p5") })
        let data = ["preferences": Fixtures.json([bookmark])]
        session.apply(Fixtures.wsEvent("preferences_changed", data: data))
        session.apply(Fixtures.wsEvent("preferences_deleted", data: data))
        await gate.open()
        await task.value
        #expect(!session.isSavingPost("p5"))
        #expect(session.savedPostIds.isEmpty)
    }

    @Test func duplicatePreferenceEventDoesNotCancelAnUnsave() async {
        let server = MockServer()
        let gate = Gate()
        server.transport.on("GET", "users/me/preferences", object: [bookmark])
        server.transport.on("POST", "users/me1/preferences/delete") { _ in
            await gate.wait()
            return .ok
        }
        let session = await server.startedSession()
        defer { session.stop() }
        let task = Task { await session.setSaved(postId: "p5", saved: false) }
        #expect(await eventually { session.isSavingPost("p5") })
        session.apply(Fixtures.wsEvent("preferences_changed", data: ["preferences": Fixtures.json([bookmark])]))
        #expect(session.isSavingPost("p5"))
        await gate.open()
        await task.value
        #expect(session.savedPostIds.isEmpty)
    }

    @Test(arguments: [true, false])
    func ignoresDelayedRequestsAfterAccountChange(failure: Bool) async {
        let server = MockServer()
        let gate = Gate()
        let post = Fixtures.post("stale", channel: "c-town", user: "u3", message: "old", createAt: 1)
        let list = FakeResponse.object(Fixtures.postList([post]))
        server.transport.on("GET", "users/me1/posts/flagged") { _ in
            await gate.wait()
            return failure ? .error(401) : list
        }
        server.transport.on("PUT", "users/me1/preferences") { _ in
            await gate.wait()
            return failure ? .error(401) : .ok
        }
        let session = await server.startedSession()
        defer { session.stop() }
        session.preferences = [Preference(userId: "me1", category: "flagged_post", name: "stale", value: "true")]
        let save = Task { await session.setSaved(postId: "p5", saved: true) }
        let page = Task { await session.savedPosts(page: 0, perPage: 10) }
        #expect(await eventually {
            session.isSavingPost("p5") && server.transport.count("GET", "users/me1/posts/flagged") == 1
        })
        session.updateToken("next")
        await gate.open()
        await save.value
        #expect(await page.value == nil)
        #expect(session.savedPostIds == ["stale"])
        #expect(session.posts["stale"] == nil)
        #expect(session.connection == .connected)
    }

    @Test func rejectsPendingDeletedSystemAndBurnOnReadPosts() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        session.posts["p3"]?.type = "system_join_channel"
        session.posts["p4"]?.deleteAt = 42
        session.posts["p5"]?.type = PostType.burnOnRead
        session.addPending(Post(id: "pending", userId: session.myId, channelId: "c-town", message: "Test"))
        for id in ["p3", "p4", "p5", "pending", "missing"] {
            await session.setSaved(postId: id, saved: true)
        }
        #expect(server.transport.count("PUT", "users/me1/preferences") == 0)
    }

    @Test func loadsOnlySavedMessagesAndKeepsNewerEdits() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        session.deletedPostIds.insert("deletedRoot")
        session.preferences = ["p5", "reply", "gone", "burn", "orphan"].map {
            Preference(userId: "me1", category: "flagged_post", name: $0, value: "true")
        }
        server.transport.on("GET", "users/me1/posts/flagged", object: Fixtures.postList([
            Fixtures.post("p5", channel: "c-town", user: "me1", message: "old", createAt: 10),
            Fixtures.post("reply", channel: "c-dev", user: "u3", message: "saved", createAt: 30, rootId: "root"),
            Fixtures.post("orphan", channel: "c-town", user: "u3", message: "deleted", createAt: 35, rootId: "deletedRoot"),
            Fixtures.post("other", channel: "c-town", user: "u3", message: "other", createAt: 40),
            Fixtures.post("gone", channel: "c-town", user: "u3", message: "", createAt: 50, deleteAt: 60),
            Fixtures.post("burn", channel: "c-town", user: "u3", message: "", createAt: 70, type: PostType.burnOnRead),
        ]))
        let ids = await session.savedPosts(page: 1, perPage: 5)
        #expect(server.transport.last("GET", "users/me1/posts/flagged")?.query == ["page": "1", "per_page": "5"])
        #expect(ids == ["reply", "p5"])
        #expect(session.posts["p5"]?.message == "message 5")
        #expect(session.posts["reply"]?.rootId == "root")
        #expect(session.users["u3"]?.username == "carol")
        #expect(session.posts["orphan"] == nil)
        #expect(session.posts["burn"] == nil)
        #expect(session.posts["gone"] == nil)
        #expect(session.posts["other"] == nil)
    }
}
