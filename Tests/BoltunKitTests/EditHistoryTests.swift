import Foundation
import Testing
@testable import BoltunKit

@MainActor @Suite struct EditHistoryTests {
    let path = "posts/p5/edit_history"

    func record(_ id: String, text: String, edited: Int64) -> [String: Any] {
        var post = Fixtures.post(id, channel: "c-town", user: "me1", message: text, createAt: 500, deleteAt: 900)
        post["original_id"] = "p5"
        post["edit_at"] = edited
        return post
    }

    @Test func versionsStaySeparateFromPostsAndPreserveHistoricalTimestamps() async throws {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        session.posts["p5"]?.editAt = 900
        let timeline = session.timelines
        let posts = session.posts
        let original = record("original", text: "first", edited: 0)
        var middle = record("middle", text: "**second**", edited: 700)
        middle["metadata"] = ["files": [["id": "file", "name": "notes.txt"]]]
        let duplicate = record("metadata-change", text: "**second**", edited: 700)
        server.transport.on("GET", path, object: [original, middle, middle, duplicate])
        let result = await session.editHistory(postId: "p5")
        guard case .versions(let versions) = result else { Issue.record("Expected history"); return }
        #expect(versions.map(\.id) == ["p5", "middle", "original"])
        #expect(versions.map(\.timestamp) == [900, 700, 500])
        #expect(versions.map(\.isOriginal) == [false, false, true])
        #expect(versions.map(\.message) == ["message 5", "**second**", "first"])
        #expect(versions[1].filenames == ["notes.txt"])
        #expect(server.transport.count("GET", path) == 1)
        #expect(session.posts == posts)
        #expect(session.timelines == timeline)
        #expect(session.threads.isEmpty)
    }

    @Test func rejectsIneligibleMessagesBeforeFetching() async throws {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        var post = try #require(session.posts["p5"])
        #expect(!session.canViewEditHistory(of: post))
        post.editAt = 900
        #expect(session.canViewEditHistory(of: post))
        for change: (inout Post) -> Void in [
            { $0.userId = "u2" }, { $0.deleteAt = 900 }, { $0.type = "system_ephemeral" },
            { $0.type = PostType.burnOnRead }, { $0.pendingPostId = $0.id }, { $0.editAt = 0 },
        ] {
            var copy = post
            change(&copy)
            session.posts["p5"] = copy
            #expect(await session.editHistory(postId: "p5") == .unavailable)
        }
        session.posts["p5"] = post
        session.pendingPostIds.insert("p5")
        #expect(await session.editHistory(postId: "p5") == .unavailable)
        session.pendingPostIds.remove("p5")
        session.members["c-town"] = nil
        #expect(await session.editHistory(postId: "p5") == .unavailable)
        #expect(server.transport.count("GET", path) == 0)
    }

    @Test func excludesUnrelatedAndConcealedHistoryRecords() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        session.posts["p5"]?.editAt = 900
        let rejected = [
            ("original_id", "other"), ("id", "p5"), ("user_id", "other"), ("channel_id", "c-dev"),
            ("root_id", "other"), ("type", "system_ephemeral"), ("type", PostType.burnOnRead),
        ].map { key, value in
            record("old", text: "foreign", edited: 0).merging([key: value]) { _, new in new }
        }
        server.transport.on("GET", path, object: rejected)
        #expect(await session.editHistory(postId: "p5") == .unavailable)
        #expect(session.posts["old"] == nil)
    }

    @Test func missingAndRestrictedHistoryAreDifferentFromRetryableErrors() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        session.posts["p5"]?.editAt = 900
        for (status, expected) in [(403, EditHistory.forbidden), (404, .unavailable), (405, .unavailable), (500, .failed)] {
            server.transport.on("GET", path, .error(status))
            #expect(await session.editHistory(postId: "p5") == expected)
            #expect(session.lastError == nil)
        }
        server.transport.on("GET", path, .error(401))
        #expect(await session.editHistory(postId: "p5") == .forbidden)
        #expect(session.connection == .unauthorized)
    }

    @Test(arguments: ["account", "deleted", "membership", "edited", "stop"])
    func discardsLateResults(_ action: String) async throws {
        let server = MockServer()
        let gate = Gate()
        let response = FakeResponse.object([record("old", text: "first", edited: 0)])
        server.hold("GET", path, gate: gate) { _ in response }
        let session = await server.startedSession()
        defer { session.stop() }
        session.posts["p5"]?.editAt = 900
        let task = Task { await session.editHistory(postId: "p5") }
        #expect(await eventually { server.transport.count("GET", path) == 1 })
        switch action {
        case "account": session.updateToken(nil)
        case "deleted": session.removePost("p5")
        case "membership": session.members["c-town"] = nil
        case "edited": session.posts["p5"]?.editAt = 1200
        default: session.stop()
        }
        await gate.open()
        #expect(await task.value == .unavailable)
        #expect(session.posts["old"] == nil)
    }
}
