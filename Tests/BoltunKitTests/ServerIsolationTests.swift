import Foundation
import Testing
@testable import BoltunKit

private struct ServerTransport: HTTPTransport {
    let servers: [Int: MockServer]

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard request.url?.host() == "chat.example.com", let port = request.url?.port, let server = servers[port] else {
            throw FakeTransportError()
        }
        return try await server.transport.send(request)
    }
}

@MainActor
struct ServerIsolationTests {
    @Test(arguments: [2, 3])
    func matchingIDsStayLocal(count: Int) async throws {
        let ports = Array(8065..<(8065 + count))
        let configs = ports.map { ServerConfig(name: "Node \($0)", url: URL(string: "https://chat.example.com:\($0)")!) }
        let credentials = MemoryCredentialStore()
        let servers = Dictionary(uniqueKeysWithValues: ports.map { ($0, MockServer()) })
        for (port, config) in zip(ports, configs) {
            try credentials.setToken("sample-\(port)", for: config.id)
            let server = try #require(servers[port])
            server.setPosts("c-town", [Fixtures.post("p1", channel: "c-town", user: "me1", message: "history-\(port)", createAt: 100)])
            server.acceptPosts()
            server.transport.on("POST", "files", object: ["file_infos": [["id": "shared", "name": "sample.txt"]]])
            server.transport.on("POST", "users/logout", .ok)
        }
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let storage = UserStorage(home: home)
        try storage.save(AppState(servers: configs))
        let model = AppModel(store: storage, credentials: credentials, transport: ServerTransport(servers: servers)) { url, token in
            servers[url.port!]!.realtimeFactory()(url, token)
        }
        defer { model.stopAll() }
        await model.startAll()
        #expect(Set(model.sessions.values.map { $0.client.cacheID }).count == count)
        for (port, config) in zip(ports, configs) {
            await model.select(serverId: config.id)
            let session = try #require(model.selectedSession)
            #expect(session.serverId == config.id)
            #expect(session.posts["p1"]?.message == "history-\(port)")
            session.updateDraft("note-\(port)", channelId: "c-town", rootId: "p1")
            let connector = try #require(servers[port]?.connector)
            try #require(await eventually { connector.socket(0) != nil })
            #expect(connector.urls.first == session.client.webSocketURL)
            #expect(connector.tokens == ["sample-\(port)"])
            let socket = try #require(connector.socket(0))
            socket.push(Fixtures.hello("connection"))
            let post = Fixtures.post("live", channel: "c-town", user: "u2", message: "event-\(port)", createAt: 700)
            socket.push(Fixtures.event("posted", data: ["post": Fixtures.json(post)], channel: "c-town", seq: 1))
        }
        model.appDidResignActive()
        for (port, config) in zip(ports, configs) {
            let session = try #require(model.session(for: config.id))
            #expect(await eventually { session.posts["live"]?.message == "event-\(port)" })
            let drafts = try TextDrafts(storage: storage, server: config) {}
            #expect(drafts.text(for: .init(userId: "me1", channelId: "c-town", rootId: "p1")) == "note-\(port)")
            let file = try await session.client.uploadFile(channelId: "c-town", filename: "sample.txt", data: Data("payload-\(port)".utf8))
            #expect(await session.send("outgoing-\(port)", channelId: "c-town", fileIds: [file.id]))
        }
        await model.logout(serverId: configs[0].id)
        for (port, config) in zip(ports, configs) {
            let transport = try #require(servers[port]?.transport)
            #expect(transport.count("POST", "users/logout") == (port == 8065 ? 1 : 0))
            #expect((credentials.token(for: config.id) == nil) == (port == 8065))
            #expect(transport.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer sample-\(port)" })
            #expect(transport.count("POST", "posts") == 1)
            #expect(transport.last("POST", "posts")?.jsonObject["message"] as? String == "outgoing-\(port)")
            #expect(transport.count("POST", "files") == 1)
            let data = try #require(transport.last("POST", "files")?.httpBody)
            #expect(String(decoding: data, as: UTF8.self).contains("payload-\(port)"))
        }
    }

    @Test func addressChangeCannotReuseUndeletedCredentials() async throws {
        struct RetainedCredentials: CredentialStore {
            let id: UUID
            func token(for serverId: UUID) -> String? { serverId == id ? "fixture" : nil }
            func setToken(_ token: String, for serverId: UUID) throws {}
            func removeToken(for serverId: UUID) {}
        }

        let harness = AppHarness(lastServer: 0, lastTeam: "t1", lastChannels: ["t1": "c-town"])
        let credentials = RetainedCredentials(id: harness.first.id)
        let model = AppModel(store: harness.store, credentials: credentials)
        var edited = harness.first
        edited.url = URL(string: "https://replacement.example.com")!
        model.updateServer(edited)
        let server = harness.server
        let restarted = AppModel(store: harness.store, credentials: credentials, transport: server.transport, realtimeFactory: server.realtimeFactory())
        defer { restarted.stopAll() }
        await restarted.startAll()
        let replacement = try #require(restarted.selectedServer)
        #expect(replacement.id != edited.id)
        #expect(replacement.url == edited.url)
        #expect(replacement.lastTeamId == nil)
        #expect(replacement.lastChannelByTeam.isEmpty)
        #expect(restarted.needsLogin.contains(replacement.id))
        #expect(server.transport.requests.isEmpty)
    }

    @Test func defaultTransportDoesNotShareSessionsOrCaches() throws {
        let harness = AppHarness()
        let model = AppModel(store: harness.store, credentials: harness.credentials)
        let first = try #require(model.makeSession(for: harness.first).client.transport as? URLSessionTransport)
        let second = try #require(model.makeSession(for: harness.second).client.transport as? URLSessionTransport)
        #expect(first.session !== second.session)
        #expect(first.session.configuration.urlCache !== second.session.configuration.urlCache)
    }
}
