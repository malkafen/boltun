import Foundation
import Testing
@testable import BoltunKit

@MainActor @Suite struct PostReminderTests {
    let path = "users/me1/posts/p4/reminder"
    let start = Date(timeIntervalSince1970: 1_800_000_000.25)

    @Test func sendsUnixSecondsForTheSignedInUserAndTheActualReply() async throws {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        session.now = { start }
        session.posts["p4"]?.rootId = "p3"
        server.transport.on("POST", path, .ok)
        #expect(await session.setReminder(postId: "p4", at: start.addingTimeInterval(1800)))
        let request = try #require(server.transport.last("POST", path))
        #expect(request.jsonObject.count == 1)
        #expect(request.jsonObject["target_time"] as? Int64 == 1_800_001_800)
        #expect(server.transport.count("POST", "posts") == 0)
        #expect(session.pendingReminderPostIds.isEmpty)
    }

    @Test func pastAndIneligibleRemindersNeverReachTheServer() async throws {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        session.now = { start }
        let post = try #require(session.posts["p4"])
        #expect(session.canSetReminder(for: post))
        for delta: Double in [-1, 0, 0.5] {
            #expect(await !session.setReminder(postId: post.id, at: start.addingTimeInterval(delta)))
            #expect(session.lastError == "Choose a future reminder time.")
        }
        let future = start.addingTimeInterval(3600)
        session.pendingPostIds.insert(post.id)
        #expect(await !session.setReminder(postId: post.id, at: future))
        session.pendingPostIds.remove(post.id)
        session.posts["p4"]?.type = "system_join_channel"
        #expect(await !session.setReminder(postId: post.id, at: future))
        session.posts["p4"]?.type = PostType.burnOnRead
        #expect(await !session.setReminder(postId: post.id, at: future))
        session.posts["p4"]?.type = ""
        session.posts["p4"]?.deleteAt = 1
        #expect(await !session.setReminder(postId: post.id, at: future))
        session.posts["p4"] = nil
        #expect(await !session.setReminder(postId: post.id, at: future))
        #expect(server.transport.count("POST", path) == 0)
    }

    @Test func repeatedClicksAreBlockedUntilTheRequestFinishesAndFailuresCanBeRetried() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        session.now = { start }
        let gate = Gate()
        server.hold("POST", path, gate: gate) { _ in .error(403, message: "Not allowed") }
        let future = start.addingTimeInterval(7200)
        let first = Task { await session.setReminder(postId: "p4", at: future) }
        #expect(await eventually { server.transport.count("POST", path) == 1 })
        #expect(session.pendingReminderPostIds.contains("p4"))
        #expect(await !session.setReminder(postId: "p4", at: future))
        await gate.open()
        #expect(await !first.value)
        #expect(server.transport.count("POST", path) == 1)
        #expect(session.pendingReminderPostIds.isEmpty)
        #expect(session.lastError == "Not allowed")
        server.transport.on("POST", path, .ok)
        #expect(await session.setReminder(postId: "p4", at: future))
        #expect(session.lastError == nil)
    }

    @Test func lateResponseDoesNotAffectAnotherSession() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        let gate = Gate()
        server.hold("POST", path, gate: gate) { _ in .error(401) }
        let first = Task { await session.setReminder(postId: "p4", at: Date().addingTimeInterval(3600)) }
        #expect(await eventually { server.transport.count("POST", path) == 1 })
        session.updateToken(nil)
        await gate.open()
        #expect(await !first.value)
        #expect(session.connection == .connected)
        #expect(session.lastError == nil)
        #expect(session.pendingReminderPostIds.isEmpty)
    }
}
