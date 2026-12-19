import Foundation
import Testing
@testable import BoltunKit

struct StallingTransport: HTTPTransport {
    let base: HTTPTransport
    let stalledHost: String

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if request.url?.host() == stalledHost {
            try await Task.sleep(for: .seconds(3600))
        }
        return try await base.send(request)
    }
}

@MainActor
@Suite struct AppModelStartupTests {
    @Test func selectedServerRestoresWhileAnotherServerStalls() async throws {
        let harness = AppHarness(lastTeam: "t1", lastChannels: ["t1": "c-dev"])
        let transport = StallingTransport(base: harness.server.transport, stalledHost: "two.example.com")
        let app = AppModel(store: harness.store, credentials: harness.credentials, transport: transport, realtimeFactory: harness.server.realtimeFactory())
        let startup = Task { await app.startAll() }
        let restored = await eventually(timeout: .seconds(90)) { app.selectedSession?.currentChannelId == "c-dev" }
        #expect(restored)
        #expect(app.session(for: harness.second.id)?.connection == .connecting)
        startup.cancel()
        app.stopAll()
    }
}

private final class DelayedCredentials: CredentialStore, @unchecked Sendable {
    private let blocked: UUID
    private let tokens: MemoryCredentialStore
    private let lock = NSLock()
    private let gate = DispatchSemaphore(value: 0)
    private var reads = 0
    private var mainThread = false

    init(_ harness: AppHarness) {
        blocked = harness.first.id
        tokens = harness.credentials
    }

    var readCount: Int { lock.withLock { reads } }
    var readOnMainThread: Bool { lock.withLock { mainThread } }

    func token(for serverId: UUID) -> String? {
        let snapshot = tokens.token(for: serverId)
        let wait = lock.withLock {
            if Thread.isMainThread { mainThread = true }
            guard serverId == blocked else { return false }
            reads += 1
            return reads == 1 && !Thread.isMainThread
        }
        if wait, gate.wait(timeout: .now() + 30) == .timedOut {
            Issue.record("Credential read was not released.")
        }
        return snapshot
    }

    func release() { gate.signal() }

    func setToken(_ token: String, for serverId: UUID) throws {
        try tokens.setToken(token, for: serverId)
    }

    func removeToken(for serverId: UUID) {
        tokens.removeToken(for: serverId)
    }
}

@MainActor
@Suite struct AppModelKeychainTests {
    private func makeApp(_ harness: AppHarness, _ store: DelayedCredentials) -> AppModel {
        AppModel(store: harness.store, credentials: store, transport: harness.server.transport, realtimeFactory: harness.server.realtimeFactory())
    }

    @Test func anotherServerCanConnectAndBeSelectedDuringAKeychainPrompt() async throws {
        let harness = AppHarness()
        let store = DelayedCredentials(harness)
        let app = makeApp(harness, store)
        defer { app.stopAll() }
        let startup = Task { await app.startAll() }
        #expect(await eventually { store.readCount == 1 && app.session(for: harness.second.id)?.connection == .connected })
        #expect(!store.readOnMainThread)
        #expect(app.isReadingCredentials(for: harness.first.id))
        #expect(!app.isReadingCredentials(for: harness.second.id))
        #expect(app.selectedSession == nil)
        #expect(app.needsLogin.isEmpty)
        await app.select(serverId: harness.second.id)
        #expect(app.selectedSession?.currentChannelId == "c-town")
        await app.startAll()
        #expect(store.readCount == 1)
        store.release()
        await startup.value
        #expect(!app.isReadingCredentials(for: harness.first.id))
        #expect(app.selectedServerId == harness.second.id)
        #expect(app.session(for: harness.first.id)?.connection == .connected)
        #expect(app.session(for: harness.first.id)?.currentChannelId == nil)
    }

    @Test(arguments: ["logout", "remove", "edit", "stop", "cancel", "login", "failedLogin"])
    func lateKeychainReadCannotRestoreAnInvalidatedSession(_ action: String) async throws {
        let harness = AppHarness()
        try harness.store.save(AppState(servers: [harness.first]))
        let store = DelayedCredentials(harness)
        let app = makeApp(harness, store)
        defer { store.release(); app.stopAll() }
        let id = harness.first.id
        var completed = false
        let startup = Task {
            await app.startAll()
            completed = true
        }
        #expect(await eventually { store.readCount == 1 })
        switch action {
        case "logout": await app.logout(serverId: id)
        case "remove": await app.removeServer(id)
        case "edit":
            var server = harness.first
            server.url = URL(string: "https://changed.example.com")!
            app.updateServer(server)
        case "stop": app.stopAll()
        case "cancel": startup.cancel()
        case "login": try await app.login(serverId: id, accessToken: "fresh")
        default:
            harness.server.transport.on("GET", "users/me", .error(401))
            await #expect(throws: APIError.self) { try await app.login(serverId: id, accessToken: "bad") }
        }
        #expect(await eventually(timeout: .seconds(5)) { completed })
        store.release()
        await startup.value
        #expect(!store.readOnMainThread)
        #expect(store.readCount == 1)
        #expect(!harness.server.transport.requests.contains { $0.value(forHTTPHeaderField: "Authorization") == "Bearer token-1" })
        if action == "login" {
            #expect(app.selectedSession?.client.token == "fresh")
            #expect(app.selectedSession?.connection == .connected)
        } else {
            #expect(app.session(for: id) == nil)
        }
        #expect(!app.isReadingCredentials(for: id))
        #expect(app.needsLogin.contains(id) == ["logout", "failedLogin"].contains(action))
        if action == "edit" {
            #expect(app.servers[0].id != id)
            #expect(app.needsLogin == [app.servers[0].id])
        }
    }

    @Test func restartingReadsTheCurrentTokenAndIgnoresAnEarlierPrompt() async throws {
        let harness = AppHarness()
        let store = DelayedCredentials(harness)
        let app = makeApp(harness, store)
        defer { store.release(); app.stopAll() }
        let first = Task { await app.startAll() }
        #expect(await eventually { store.readCount == 1 && app.session(for: harness.second.id)?.connection == .connected })
        app.stopAll()
        try store.setToken("new-first", for: harness.first.id)
        try store.setToken("new-second", for: harness.second.id)
        await app.startAll()
        store.release()
        await first.value
        #expect(store.readCount == 2)
        #expect(app.selectedSession?.client.token == "new-first")
        #expect(app.session(for: harness.second.id)?.client.token == "new-second")
    }
}
