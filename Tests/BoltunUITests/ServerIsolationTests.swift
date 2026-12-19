import Foundation
import Testing
@testable import BoltunKit
@testable import BoltunUI

@MainActor
struct ServerIsolationUITests {
    @Test(arguments: [2, 3])
    func switchingBeforeWorkspaceAppears(count: Int) async throws {
        let servers = (0..<count).map { Harness.server("Node \($0)", port: 8065 + $0) }
        let harness = await Harness.connected(servers)
        let model = harness.model
        defer { model.stopAll() }
        let router = AppRouter(model: model)
        let first = try #require(model.selectedSession)
        let owner = router.workspaces.workspace(for: first, serverURL: first.client.baseURL)
        let target = ComposerTarget(channelId: "c1")
        owner.composer(for: target).replaceText("Draft for first server")
        await router.route(serverId: servers[0].id, teamId: "t1", channelId: "c1", rootId: "only-on-first")
        router.send(.highlightPost(postId: "p1"))
        try #require(router.pendingThreadRootId == "only-on-first")
        for server in servers.dropFirst() {
            await model.select(serverId: server.id)
            let current = try #require(model.selectedSession)
            let workspace = router.workspaces.workspace(for: current, serverURL: server.url)
            await workspace.consumePendingRoute(router)
            #expect(workspace.composer(for: target).text.isEmpty)
            #expect(workspace.threadRootId == nil)
            #expect(workspace.highlightedPostId == nil)
            #expect(router.pendingPostId == nil)
            #expect(router.pendingThreadRootId == nil)
        }
        #expect(harness.transport.requests(matching: "GET posts/only-on-first/thread").isEmpty)
        await model.select(serverId: first.serverId)
        let stale = try #require(router.workspaces.existing(serverId: servers[1].id))
        await stale.consumePendingRoute(router)
        await owner.consumePendingRoute(router)
        #expect(owner.composer(for: target).text == "Draft for first server")
        #expect(owner.highlightedPostId == "p1")
        let requests = harness.transport.requests(matching: "GET posts/only-on-first/thread")
        #expect(requests.map { $0.url?.port } == [8065])
    }

    @Test func newLoginDoesNotInheritPendingRoutes() async throws {
        let harness = await Harness.connected()
        defer { harness.model.stopAll() }
        let router = AppRouter(model: harness.model)
        let server = harness.model.servers[0]
        router.send(.openThread(rootId: "old"))
        try await harness.model.login(serverId: server.id, accessToken: "new")
        #expect(router.consumePendingThreadRootId() == nil)
        router.send(.highlightPost(postId: "new"))
        #expect(router.consumePendingPostId() == "new")
        #expect(router.consumePendingThreadRootId() == nil)
    }

    @Test func changingAddressDuringSSODiscardsCallback() async {
        final class Authenticator: WebAuthenticating {
            let action: () -> Void
            init(_ action: @escaping () -> Void) { self.action = action }
            func authenticate(url: URL, callbackScheme: String) async throws -> URL {
                action()
                return URL(string: "mmauth://callback?MMAUTHTOKEN=sample")!
            }
        }
        let server = Harness.server()
        let harness = Harness(servers: [server])
        let auth = Authenticator {
            var edited = server
            edited.url = URL(string: "https://replacement.example.com")!
            harness.model.updateServer(edited)
        }
        let login = LoginViewModel(model: harness.model, serverId: server.id, authenticator: auth)
        #expect(!(await login.signIn(with: .openid)))
        #expect(login.errorMessage != nil)
        login.loginId = "sample"
        login.password = "sample"
        #expect(!(await login.submit()))
        #expect(harness.transport.requests.isEmpty)
    }

    @Test func imagesNeverContactAnotherServer() async {
        let transport = FakeTransport()
        let client = APIClient(baseURL: URL(string: "https://chat.example.com/a")!, token: "fixture", transport: transport)
        let store = ImageStore()
        let counter = Counter()
        store.fetcher = { _, _ in
            counter.increment()
            return (Data(), nil)
        }
        for raw in [
            "https://chat.example.com/b/api/v4/files/x", "https://chat.example.com/ab/api/v4/files/x",
            "https://chat.example.com:8066/a/api/v4/files/x", "https://other.example.com/a/api/v4/files/x",
            "https://chat.example.com/a/api/v4/users/me", "https://chat.example.com/a/api/v4/files/x/other",
            "https://chat.example.com/a/api/v4/posts/x", "https://chat.example.com/a/api/v4/files/%2e%2e"
        ] {
            let url = URL(string: raw)!
            #expect(await store.image(for: url, client: client, maxPixel: 32) == nil)
        }
        #expect(counter.value == 0)
        for url in [client.profileImageURL(userId: "x"), client.customEmojiImageURL(id: "x"), client.teamIconURL(teamId: "x"),
                    client.fileURL(id: "x"), client.filePreviewURL(id: "x"), client.fileThumbnailURL(id: "x")] {
            #expect(ImageStore.authorizedClient(for: url, client: client) != nil)
        }
    }
}
