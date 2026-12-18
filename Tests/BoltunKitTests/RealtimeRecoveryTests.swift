import Foundation
import Testing
@testable import BoltunKit

private struct DelayedCloseConnector: WebSocketConnector, WebSocketConnection {
    let first = FakeSocket()
    let replacements = FakeConnector()
    let attempts = Counter()
    var failPing = false

    func connect(url: URL, token: String) -> WebSocketConnection {
        if attempts.next() == 1 { return self }
        return replacements.connect(url: url, token: token)
    }

    func send(_ text: String) async throws {
        if failPing { throw SocketClosed() }
        try await first.send(text)
    }

    func receive() async throws -> String { try await first.receive() }

    func close() {}
}

@Suite struct RealtimeRecoveryTests {
    func make(_ connector: WebSocketConnector) -> RealtimeClient {
        RealtimeClient(
            url: APIClient(baseURL: MockServer.baseURL).webSocketURL,
            token: "test", connector: connector, handshakeTimeout: nil,
            sleeper: SleepRecorder().sleeper
        )
    }

    @Test func mixedCaseHTTPSKeepsWebSocketEncrypted() throws {
        let url = try APIClient.normalize("HTTPS://chat.example.com")
        #expect(APIClient(baseURL: url).webSocketURL.scheme == "wss")
    }

    @Test func reconnectDoesNotWaitForOldReceiveOrAcceptItsLateEvent() async throws {
        let connector = DelayedCloseConnector()
        let client = make(connector)
        let collector = EventCollector(client)
        await client.start()
        connector.first.push(Fixtures.hello("conn1"))
        #expect(await eventuallyAsync { await collector.connections == [false] })
        await client.reconnectNow()
        #expect(await eventuallyAsync { connector.replacements.socket(0) != nil })
        connector.first.push(Fixtures.event("typing", seq: 1))
        connector.first.close()
        let next = try #require(connector.replacements.socket(0))
        next.push(Fixtures.hello("conn1"))
        next.push(Fixtures.event("status_change", seq: 1))
        #expect(await eventuallyAsync { await collector.received.last?.event == "status_change" })
        await client.stop()
        #expect(await eventuallyAsync { await collector.finished })
        #expect(await collector.received.map(\.event) == ["status_change"])
        #expect(await collector.disconnects == 1)
    }

    @Test func failedInitialPingRetriesAndRecoversMissedEvents() async throws {
        let connector = DelayedCloseConnector(failPing: true)
        let client = make(connector)
        let collector = EventCollector(client)
        await client.start()
        #expect(await eventuallyAsync { connector.replacements.socket(0) != nil })
        connector.first.close()
        let next = try #require(connector.replacements.socket(0))
        next.push(Fixtures.hello("conn2"))
        #expect(await eventuallyAsync { await collector.connections == [true] })
        await client.stop()
    }

    @Test func resumeKeepsSequenceAndRejectsMalformedReplies() async throws {
        let connector = FakeConnector()
        let client = make(connector)
        let collector = EventCollector(client)
        await client.start()
        #expect(await eventuallyAsync { connector.socket(0) != nil })
        let first = try #require(connector.socket(0))
        first.push(Fixtures.hello("conn1"))
        first.push(Fixtures.event("typing", seq: 1))
        #expect(await eventuallyAsync { await collector.received.count == 1 })
        first.close()
        #expect(await eventuallyAsync { connector.socket(1) != nil })
        let second = try #require(connector.socket(1))
        second.push("invalid")
        second.push(Fixtures.hello("conn1"))
        second.push(Fixtures.event("typing", seq: 1))
        second.push(Fixtures.event("typing", seq: .max))
        second.push(Fixtures.event("typing", seq: 2))
        #expect(await eventuallyAsync { await collector.received.last?.seq == 2 })
        #expect(await collector.received.map(\.seq) == [1, 2])
        #expect(await collector.connections == [false, false])
        second.close()
        #expect(await eventuallyAsync { connector.socket(2) != nil })
        let third = try #require(connector.socket(2))
        third.push(Fixtures.hello("conn1", seq: 4))
        #expect(await eventuallyAsync { await collector.connections == [false, false, true] })
        await client.stop()
    }
}

@MainActor
@Suite struct SessionRecoveryTests {
    @Test func stoppedStartupCannotCompleteNewStartup() async {
        let server = MockServer()
        let first = Gate()
        let second = Gate()
        server.hold("GET", "users/me", gate: first) { _ in .object(Fixtures.user("old", "old")) }
        let session = server.session()
        let oldStart = Task { await session.start() }
        #expect(await eventually { server.transport.count("GET", "users/me") == 1 })
        session.stop()
        session.updateToken("new")
        server.hold("GET", "users/me", gate: second) { _ in .object(Fixtures.user("me1", "alice")) }
        let newStart = Task { await session.start() }
        #expect(await eventually { server.transport.count("GET", "users/me") == 2 })
        await first.open()
        await oldStart.value
        #expect(session.connection == .connecting)
        #expect(session.me == nil)
        await second.open()
        await newStart.value
        #expect(session.connection == .connected)
        #expect(session.myId == "me1")
        #expect(await eventually { server.connector.tokens == ["new"] })
        session.stop()
    }

    @Test func lateUnauthorizedVerificationCannotExpireNewSession() async {
        let server = MockServer()
        let session = await server.startedSession(team: nil)
        let gate = Gate()
        server.hold("GET", "users/me", gate: gate) { _ in .error(401) }
        let verification = Task { await session.verifySession() }
        #expect(await eventually { server.transport.count("GET", "users/me") == 2 })
        session.stop()
        session.updateToken("new")
        server.transport.on("GET", "users/me", object: Fixtures.user("me1", "alice"))
        await session.start()
        await gate.open()
        await verification.value
        #expect(session.connection == .connected)
        session.stop()
    }

    @Test func stoppedSessionIgnoresQueuedEvents() async {
        let server = MockServer()
        let session = await server.startedSession(team: nil)
        session.stop()
        await session.handle(realtime: .connected(needsResync: true))
        await session.handle(realtime: .event(Fixtures.wsEvent("status_change", data: ["user_id": "u2", "status": "away"])))
        await session.handle(realtime: .disconnected("closed"))
        #expect(session.connection == .idle)
        #expect(session.statuses["u2"] == nil)
        #expect(server.transport.count("GET", "users/me") == 1)
    }
}
