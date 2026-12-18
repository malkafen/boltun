import Foundation
import Testing
@testable import BoltunKit

@MainActor
@Suite struct SessionReloadTests {
    @Test(arguments: [true, false])
    func restartIgnoresPreviousTeamRequest(unauthorized: Bool) async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        let path = "users/me/teams/t1/channels"
        let gate = Gate()
        server.hold("GET", path, gate: gate) { _ in
            if unauthorized { return .error(401) }
            return .object([Fixtures.channel("c-town", team: "t1", name: "town-square", display: "Old")])
        }
        let previous = Task { await session.resync() }
        #expect(await eventually { server.transport.count("GET", path) == 2 })
        session.stop()
        session.updateToken("new")
        server.transport.on("GET", path, object: [
            Fixtures.channel("c-town", team: "t1", name: "town-square", display: "New"),
        ])
        let restart = Task { await session.start() }
        #expect(await eventually { session.connection == .connected })
        await gate.open()
        await previous.value
        await restart.value
        #expect(server.transport.count("GET", path) == 3)
        #expect(session.connection == .connected)
        #expect(session.channels["c-town"]?.displayName == "New")
    }

    @Test func resyncFetchesLatestWhileHistoryIsPending() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        let path = "channels/c-town/posts"
        let gate = Gate()
        server.transport.on("GET", path) { request in
            if request.query["before"] != nil { await gate.wait() }
            return .object(server.page(channelId: "c-town", query: request.query))
        }
        let older = Task { await session.loadOlder(channelId: "c-town") }
        #expect(await eventually { server.transport.count("GET", path) == 2 })
        server.addPost(Fixtures.post("p6", channel: "c-town", user: "u2", message: "missed", createAt: 600))
        await session.handle(realtime: .connected(needsResync: true))
        #expect(session.timelines["c-town"]?.postIds == ["p4", "p5", "p6"])
        await gate.open()
        await older.value
        #expect(session.timelines["c-town"]?.postIds == ["p4", "p5", "p6"])
        #expect(session.timelines["c-town"]?.hasMoreOlder == true)
        #expect(session.timelines["c-town"]?.isLoading == false)
    }
}
