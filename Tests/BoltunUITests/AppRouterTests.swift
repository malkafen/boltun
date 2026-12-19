@testable import BoltunKit
import Foundation
import Testing
@testable import BoltunUI

@MainActor
struct AppRouterTests {
    private func gatedRouter(_ method: String, _ path: String) async -> (AppRouter, ServerSession, GatedTransport) {
        let inner = RoutedTransport()
        for (key, response) in FakeTransport.standardRoutes {
            let parts = key.split(separator: " ", maxSplits: 1)
            inner.on(String(parts[0]), String(parts[1]), status: response.status, json: response.body)
        }
        let gate = GatedTransport(inner, method: method, path: path)
        let server = Harness.server()
        let model = AppModel(
            store: MemoryAppStateStore(AppState(servers: [server])),
            credentials: MemoryCredentialStore([server.id: "token"]),
            transport: gate
        ) { url, token in
            RealtimeClient(url: url, token: token, connector: IdleConnector())
        }
        let session = model.makeSession(for: server)
        session.preloadsTeams = false
        await model.startAll()
        return (AppRouter(model: model), session, gate)
    }

    @Test func presentsAndDismissesSheets() {
        let server = Harness.server()
        let harness = Harness(servers: [server])
        let router = AppRouter(model: harness.model)
        var shown = 0
        router.showMainWindow = { shown += 1 }
        router.presentAddServer()
        #expect(router.sheet == .addServer)
        #expect(router.sheet?.id == "add-server")
        router.presentLogin(serverId: server.id)
        #expect(router.sheet == .login(server.id))
        #expect(router.sheet?.id == "login-\(server.id.uuidString)")
        router.presentLogin(serverId: UUID())
        #expect(router.sheet == .login(server.id))
        router.dismissSheet()
        #expect(router.sheet == nil)
        #expect(shown == 2)
    }

    @Test func publishesCommands() async {
        let harness = await Harness.connected()
        defer { harness.model.stopAll() }
        let router = AppRouter(model: harness.model)
        #expect(router.lastCommand == nil)
        router.focusQuickSwitcher()
        #expect(router.lastCommand == AppCommandEvent(sequence: 1, command: .focusQuickSwitcher))
        router.focusSearch()
        router.focusComposer()
        #expect(router.lastCommand?.sequence == 3)
        #expect(router.lastCommand?.command == .focusComposer)
        router.toggleSidebar()
        #expect(!router.isSidebarVisible)
        router.toggleThreadPane()
        #expect(router.isThreadPaneVisible)
        router.toggleThreadPane()
        router.send(.openThread(rootId: "r1"))
        #expect(router.isThreadPaneVisible)
        #expect(router.consumePendingThreadRootId() == "r1")
        #expect(router.pendingThreadRootId == nil)
        router.send(.highlightPost(postId: "p1"))
        #expect(router.consumePendingPostId() == "p1")
        #expect(router.consumePendingPostId() == nil)
    }

    @Test func opensSettings() {
        let router = AppRouter(model: Harness().model)
        var opened = 0
        router.openSettingsWindow = { opened += 1 }
        router.openSettings(tab: .about)
        #expect(router.settingsTab == .about)
        router.openSettings()
        #expect(router.settingsTab == .about)
        #expect(opened == 2)
    }

    @Test func cyclesServers() async {
        let servers = [Harness.server("A", port: 1), Harness.server("B", port: 2), Harness.server("C", port: 3)]
        let harness = Harness(servers: servers)
        let router = AppRouter(model: harness.model)
        #expect(router.selectedIndex == 0)
        await router.selectNextServer()
        #expect(router.selectedIndex == 1)
        await router.selectPreviousServer()
        await router.selectPreviousServer()
        #expect(router.selectedIndex == 2)
        await router.selectNextServer()
        #expect(router.selectedIndex == 0)
        await router.selectServer(number: 2)
        #expect(router.selectedIndex == 1)
        await router.selectServer(number: 9)
        #expect(router.selectedIndex == 1)
    }

    @Test func cyclingWithSingleServerIsNoop() async {
        let harness = Harness(servers: [Harness.server()])
        let router = AppRouter(model: harness.model)
        await router.selectNextServer()
        #expect(router.selectedIndex == 0)
    }

    @Test func zoomsWithinRange() {
        let harness = Harness()
        let router = AppRouter(model: harness.model)
        router.zoomIn()
        #expect(harness.model.settings.fontScale == 1.1)
        router.zoomOut()
        router.zoomOut()
        #expect(harness.model.settings.fontScale == 0.9)
        router.resetZoom()
        #expect(harness.model.settings.fontScale == 1.0)
        for _ in 0..<30 { router.zoomIn() }
        #expect(harness.model.settings.fontScale == AppRouter.fontScaleRange.upperBound)
        #expect(!router.canZoomIn)
        for _ in 0..<30 { router.zoomOut() }
        #expect(harness.model.settings.fontScale == AppRouter.fontScaleRange.lowerBound)
        #expect(!router.canZoomOut)
        #expect(harness.store.load().settings.fontScale == AppRouter.fontScaleRange.lowerBound)
    }

    @Test func presentsLoginWhenSelectedServerNeedsIt() {
        let server = Harness.server()
        let harness = Harness(servers: [server])
        let router = AppRouter(model: harness.model)
        router.presentLoginIfNeeded()
        #expect(router.sheet == nil)
        #expect(!router.currentServerNeedsLogin)
        harness.model.addServer(name: "B", url: URL(string: "https://b.example.com")!)
        harness.model.makeSession(for: server)
        #expect(router.currentServerNeedsLogin)
        router.presentLoginIfNeeded()
        #expect(router.sheet == .login(server.id))
    }

    @Test func signOutWaitsForKeychainApproval() async {
        struct PendingCredentials: CredentialStore {
            let release = DispatchSemaphore(value: 0)
            func token(for serverId: UUID) -> String? {
                guard !Thread.isMainThread, release.wait(timeout: .now() + 30) == .success else { return nil }
                return "token"
            }
            func setToken(_ token: String, for serverId: UUID) throws {}
            func removeToken(for serverId: UUID) {}
        }

        let server = Harness.server()
        let credentials = PendingCredentials()
        let transport = FakeTransport()
        let model = AppModel(store: MemoryAppStateStore(AppState(servers: [server])), credentials: credentials, transport: transport) {
            RealtimeClient(url: $0, token: $1, connector: IdleConnector())
        }
        let router = AppRouter(model: model)
        let edit = EditServerViewModel(model: model, server: server)
        defer { model.stopAll() }
        let startup = Task { await model.startAll() }
        #expect(await eventually(timeout: 5.0) { model.isReadingCredentials(for: server.id) })
        #expect(ServerStatus(model: model, serverId: server.id).label == "Checking Keychain…")
        #expect(!router.canSignOutCurrentServer)
        edit.name = "New name"
        #expect(edit.canSave)
        edit.urlText = "https://new.example.com"
        #expect(!edit.canSave)
        await router.signOutCurrentServer()
        #expect(router.sheet == nil)
        #expect(transport.requests(matching: "POST users/logout").isEmpty)
        credentials.release.signal()
        await startup.value
        #expect(router.canSignOutCurrentServer)
        #expect(edit.canSave)
        await router.signOutCurrentServer()
        #expect(transport.requests(matching: "POST users/logout").count == 1)
    }

    @Test func signsOutCurrentServer() async {
        let harness = await Harness.connected()
        let server = harness.model.servers[0]
        let router = AppRouter(model: harness.model)
        await router.signOutCurrentServer()
        #expect(harness.model.needsLogin.contains(server.id))
        #expect(harness.credentials.token(for: server.id) == nil)
        #expect(router.sheet == .login(server.id))
        #expect(harness.transport.requests(matching: "POST users/logout").count == 1)
    }

    @Test func signOutWithoutServerIsNoop() async {
        let router = AppRouter(model: Harness().model)
        await router.signOutCurrentServer()
        #expect(router.sheet == nil)
    }

    @Test(arguments: [false, true])
    func lateLogoutDoesNotReopenDismissedLogin(signBackIn: Bool) async throws {
        let (router, session, gate) = await gatedRouter("POST", "users/logout")
        defer { router.model.stopAll() }
        let logout = Task { await router.signOutCurrentServer() }
        #expect(await eventually { gate.waitingCount == 1 })
        router.presentLoginIfNeeded()
        #expect(router.sheet == .login(session.serverId))
        if signBackIn {
            try await router.model.login(serverId: session.serverId, accessToken: "fresh")
        }
        router.dismissSheet()
        gate.releaseOne()
        await logout.value
        #expect(router.sheet == nil)
    }

    @Test func routesNotificationTargets() async {
        let first = Harness.server("A", port: 1)
        let second = Harness.server("B", port: 2)
        let harness = await Harness.connected([first, second])
        let router = AppRouter(model: harness.model)
        await router.route(serverId: second.id, teamId: "t2", channelId: "c4", rootId: "r1")
        let session = harness.model.session(for: second.id)
        #expect(harness.model.selectedServerId == second.id)
        #expect(session?.currentTeamId == "t2")
        #expect(session?.currentChannelId == "c4")
        #expect(router.pendingThreadRootId == "r1")
        await router.route(serverId: second.id, teamId: nil, channelId: "c1", rootId: nil)
        #expect(session?.currentChannelId == "c1")
        await router.route(serverId: UUID(), teamId: nil, channelId: nil)
        #expect(harness.model.selectedServerId == second.id)
    }

    @Test func routingToTheOpenChannelMarksItRead() async throws {
        let harness = await Harness.connected()
        let server = harness.model.servers[0]
        let router = AppRouter(model: harness.model)
        await router.route(serverId: server.id, teamId: "t1", channelId: "c1")
        let session = try #require(harness.model.selectedSession)
        #expect(session.currentChannelId == "c1")
        let viewed = harness.transport.requests(matching: "POST channels/members/me/view").count
        session.members["c1"]?.mentionCount = 2
        await router.route(serverId: server.id, teamId: nil, channelId: "c1")
        #expect(session.currentChannelId == "c1")
        #expect(session.unread(channelId: "c1") == .none)
        #expect(harness.transport.requests(matching: "POST channels/members/me/view").count == viewed + 1)
    }

    @Test(arguments: [false, true])
    func notificationWaitsForTeamWithoutOverridingLaterSelection(switchChannel: Bool) async {
        let (router, session, gate) = await gatedRouter("GET", "users/me/teams/t2/channels")
        defer { router.model.stopAll() }
        #expect(session.channels["c4"] == nil)
        gate.inner.on("GET", "users/me/teams/t2/channels/members", json: "[]")
        let route = Task {
            await router.route(serverId: session.serverId, teamId: "t2", channelId: "c4", rootId: "r1")
        }
        #expect(await eventually { gate.waitingCount == 1 })
        if switchChannel { await session.switchChannel(id: "c2") }
        gate.releaseOne()
        await route.value
        #expect(session.currentTeamId == (switchChannel ? "t1" : "t2"))
        #expect(session.currentChannelId == (switchChannel ? "c2" : "c4"))
        #expect(router.pendingThreadRootId == (switchChannel ? nil : "r1"))
    }

    @Test(arguments: [false, true])
    func delayedThreadDoesNotOpenOnAnotherServer(permalink: Bool) async {
        let (router, session, gate) = await gatedRouter("GET", "channels/c4/posts")
        defer { router.model.stopAll() }
        let route = Task {
            if permalink {
                _ = await router.open(url: URL(string: "http://chat.example.com:8065/team-two/pl/p9")!)
            } else {
                await router.route(serverId: session.serverId, teamId: "t2", channelId: "c4", rootId: "r9")
            }
        }
        #expect(await eventually { gate.waitingCount == 1 })
        let other = router.model.addServer(name: "Other", url: URL(string: "https://other.example.com")!)
        await router.model.select(serverId: other.id)
        gate.releaseOne()
        await route.value
        #expect(router.pendingThreadRootId == nil)
        #expect(router.pendingPostId == nil)
        #expect(router.lastRouteError == nil)
    }

    @Test func routingToSignedOutServerPresentsLogin() async {
        let server = Harness.server()
        let harness = Harness(servers: [server])
        await harness.model.startAll()
        let router = AppRouter(model: harness.model)
        await router.route(serverId: server.id, teamId: "t1", channelId: "c1")
        #expect(router.sheet == .login(server.id))
    }

    @Test func routingTimesOutWhenNotConnected() async {
        let server = Harness.server()
        let harness = Harness(servers: [server], tokens: [server.id: "token"])
        harness.model.makeSession(for: server)
        let router = AppRouter(model: harness.model)
        router.connectionTimeout = .milliseconds(50)
        #expect(await router.connectedSession(server.id) == nil)
    }

    @Test func waitsForConnection() async {
        let server = Harness.server()
        let harness = Harness(servers: [server], tokens: [server.id: "token"])
        let router = AppRouter(model: harness.model)
        router.connectionTimeout = .seconds(60)
        let startup = Task { await harness.model.startAll() }
        let connected = await router.connectedSession(server.id)
        await startup.value
        defer { harness.model.stopAll() }
        #expect(connected != nil)
        #expect(connected === harness.model.session(for: server.id))
    }

    @Test func cancelledRouteIgnoresAnAlreadyConnectedSession() async {
        let server = Harness.server()
        let harness = Harness(servers: [server], tokens: [server.id: "token"])
        let session = harness.model.makeSession(for: server)
        let router = AppRouter(model: harness.model)
        let wait = Task { await router.connectedSession(server.id) }
        wait.cancel()
        session.connection = .connected
        #expect(await wait.value == nil)
    }

    @Test func cancellationWakesAnIdleObserver() async {
        let server = Harness.server()
        let harness = Harness(servers: [server])
        var listening = false
        var finished = false
        let wait = Task {
            let result = await Observe.until(timeout: .seconds(60)) {
                listening = true
                return harness.model.session(for: server.id) != nil
            }
            finished = true
            return result
        }
        #expect(await eventually { listening })
        wait.cancel()
        #expect(await eventually(timeout: 5) { finished })
        #expect(await wait.value == false)
    }
}

@MainActor
struct AppRouterDeepLinkTests {
    let server = ServerConfig(name: "Alpha", url: URL(string: "http://chat.example.com:8065")!)

    func setUp() async -> (Harness, AppRouter) {
        let harness = await Harness.connected([server])
        return (harness, AppRouter(model: harness.model))
    }

    @Test func opensChannelLink() async {
        let (harness, router) = await setUp()
        let opened = await router.open(url: URL(string: "mattermost://chat.example.com:8065/team-two/channels/random")!)
        #expect(opened)
        #expect(harness.model.selectedSession?.currentChannelId == "c4")
        #expect(router.lastRouteError == nil)
    }

    @Test func opensTeamAndServerLinks() async {
        let (harness, router) = await setUp()
        #expect(await router.open(url: URL(string: "mattermost://chat.example.com/team-two")!))
        #expect(harness.model.selectedSession?.currentTeamId == "t2")
        #expect(await router.open(url: URL(string: "boltun://chat.example.com:8065")!))
    }

    @Test func opensPermalinkAndThread() async {
        let (harness, router) = await setUp()
        #expect(await router.open(url: URL(string: "http://chat.example.com:8065/team-two/pl/p9")!))
        #expect(harness.model.selectedSession?.currentChannelId == "c4")
        #expect(router.pendingPostId == "p9")
        #expect(router.pendingThreadRootId == "r9")
        _ = router.consumePendingThreadRootId()
        #expect(await router.open(url: URL(string: "mattermost://chat.example.com/team-two/threads/p9")!))
        #expect(router.pendingThreadRootId == "r9")
    }

    @Test func opensDirectMessage() async {
        let (harness, router) = await setUp()
        #expect(await router.open(url: URL(string: "mattermost://chat.example.com/team-one/messages/@alice")!))
        #expect(harness.model.selectedSession?.currentChannelId == "dm1")
    }

    @Test func reportsFailures() async {
        let (_, router) = await setUp()
        #expect(!(await router.open(url: URL(string: "mattermost://chat.example.com/nope/channels/x")!)))
        #expect(router.lastRouteError != nil)
        #expect(!(await router.open(url: URL(string: "mattermost://chat.example.com/team-one/channels/missing")!)))
        #expect(!(await router.open(url: URL(string: "mattermost://chat.example.com/team-one/pl/missing")!)))
        #expect(!(await router.open(url: URL(string: "mattermost://other.example.com/team")!)))
        #expect(router.lastRouteError == "No server matches other.example.com")
        #expect(!(await router.open(url: URL(string: "ftp://chat.example.com/x")!)))
    }

    @Test func forwardsUnknownWebLinks() async {
        let (_, router) = await setUp()
        var external: [URL] = []
        router.openExternalURL = { external.append($0) }
        let url = URL(string: "https://elsewhere.example.com/page")!
        #expect(!(await router.open(url: url)))
        #expect(external == [url])
        #expect(router.lastRouteError == nil)
    }
}
