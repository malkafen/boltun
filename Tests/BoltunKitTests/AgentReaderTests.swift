import Foundation
import Testing
@testable import BoltunKit

@MainActor
struct AgentReaderTests {
    private let channel: JSONObject = ["channel_id": .string("c-dev")]

    private func post(_ id: String, _ message: String, time: Int64 = 2_000, channel: String = "c-dev", type: String = "") -> [String: Any] {
        Fixtures.post(id, channel: channel, user: "u2", message: message, createAt: time, type: type)
    }

    private func texts(_ data: JSONObject) -> [String] {
        data["messages"]?.arrayValue?.compactMap { $0["text"]?.stringValue } ?? []
    }

    private func makeReader(_ session: ServerSession, _ mode: AgentMode) throws -> AgentReader {
        session.now = { Date(timeIntervalSince1970: 1) }
        return try #require(AgentReader(session: session, serverName: "Demo", channels: ["c-dev"], mode: mode,
                                       keywords: ["incident", "disk full"], mentions: true))
    }

    @Test func historyFiltersEveryToolWithoutChangingView() async throws {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        let reader = try makeReader(session, .history)
        let visible = post("a", "@alice check", time: 120)
        let other = post("b", "outside", channel: "c-dm")
        let burn = post("c", "disappearing", type: PostType.burnOnRead)
        let system = post("d", "hidden", type: PostType.ephemeral)
        let old = post("e", "earlier", time: 50)
        server.setPosts("c-dev", [visible, other, burn, system, old])
        server.transport.on("GET", "posts/a/thread", object: Fixtures.postList([visible, burn, other, old]))
        await #expect(throws: AgentToolError.self) {
            try await reader.read(.thread, arguments: ["channel_id": .string("c-dev"), "thread_id": .string("b")])
        }
        #expect(server.transport.count("GET", "posts/b/thread") == 0)
        let views = server.viewedChannels
        let member = session.members["c-dev"]
        let active = session.currentChannelId
        #expect(try await reader.read(.servers, arguments: [:])["servers"] == .array([.string("Demo")]))
        let shared = try await reader.read(.channels, arguments: [:])["channels"]?.arrayValue
        #expect(shared?.count == 1)
        #expect(shared?.first?["id"] == .string("c-dev"))
        let all = try await reader.read(.messages, arguments: channel)
        #expect(texts(all) == ["@alice check", "earlier"])
        for tool in [AgentTool.mentions, .unread, .search, .thread] {
            var args = channel
            if tool == .thread { args["thread_id"] = .string("a") }
            if tool == .search { args["query"] = .string("CHECK") }
            let result = try await reader.read(tool, arguments: args)
            #expect(texts(result) == ["@alice check"])
        }
        #expect(session.currentChannelId == active)
        #expect(server.viewedChannels == views)
        #expect(session.members["c-dev"] == member)
        #expect(server.transport.count("GET", "posts/c/reveal") == 0)
        await #expect(throws: AgentToolError.self) {
            try await reader.read(.messages, arguments: ["channel_id": .string("c-dm")])
        }
        #expect(server.transport.count("GET", "channels/c-dm/posts") == 0)
    }

    @Test func emptySearchPagesCanContinue() async throws {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        let reader = try makeReader(session, .history)
        server.setPosts("c-dev", (1...51).map { post("p\($0)", $0 == 1 ? "match" : "other", time: Int64($0)) })
        var args = channel
        args["query"] = .string("match")
        let first = try await reader.read(.search, arguments: args)
        #expect(texts(first).isEmpty)
        #expect(first["before"] == .string("p2"))
        args["before"] = first["before"]
        let last = try await reader.read(.search, arguments: args)
        #expect(texts(last) == ["match"])
        #expect(last["before"] == nil)
    }

    @Test(arguments: [AgentMode.newMessages, .triggered])
    func onlyNewAllowedEvents(_ mode: AgentMode) async throws {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        let reader = try makeReader(session, mode)
        session.isAppActive = { false }
        let events = [
            post("a", "Incident", time: 999), post("b", "Incident", channel: "c-dm"),
            post("c", "Incident", type: PostType.burnOnRead), post("d", "ordinary"), post("d", "ordinary"),
            post("e", "DISK FULL"), post("f", "hey @Alice!"), post("g", "@alice2"), post("h", "Incident")
        ]
        for event in events { session.apply(Fixtures.posted(event)) }
        let first = try await reader.read(.newMessages, arguments: [:])
        let expected = mode == .newMessages ? ["ordinary", "DISK FULL", "hey @Alice!", "@alice2", "Incident"] : ["DISK FULL", "hey @Alice!", "Incident"]
        #expect(texts(first) == expected)
        let cursor = try #require(first["cursor"])
        let next = try await reader.read(.newMessages, arguments: ["cursor": cursor])
        #expect(texts(next).isEmpty)
        for tool in [AgentTool.messages, .thread, .search, .unread, .mentions] {
            await #expect(throws: AgentToolError.self) { try await reader.read(tool, arguments: channel) }
        }
        let waiting = Task { try await reader.read(.wait, arguments: ["cursor": cursor]) }
        await Task.yield()
        session.apply(Fixtures.posted(post("i", "Incident 2")))
        let result = try await waiting.value
        #expect(texts(result) == ["Incident 2"])
        session.apply(Fixtures.wsEvent("post_deleted", data: ["post": Fixtures.json(post("i", "Incident 2"))]))
        session.apply(Fixtures.wsEvent("post_edited", data: ["post": Fixtures.json(post("e", "updated"))]))
        let remaining = try await reader.read(.newMessages, arguments: [:])
        #expect(!texts(remaining).contains("DISK FULL"))
        #expect(!texts(remaining).contains("Incident 2"))
        #expect(!texts(remaining).contains("updated"))
    }

    @Test func overflowAndCancellation() async throws {
        let session = await MockServer().startedSession()
        defer { session.stop() }
        let reader = try makeReader(session, .newMessages)
        for i in 1...201 {
            reader.receive(Post(id: "n\(i)", createAt: 2_000, userId: "u2", channelId: "c-dev", message: "\(i)"))
        }
        let result = try await reader.read(.newMessages, arguments: [:])
        #expect(result["gap"] == .bool(true))
        #expect(texts(result).count == 30)
        #expect(texts(result).first == "2")
        #expect(result["cursor"] == .number(31))
        let waiter = Task { try await reader.read(.wait, arguments: ["cursor": .number(201)]) }
        await Task.yield()
        session.removeChannelMembership("c-dev")
        await #expect(throws: AgentToolError.self) { try await waiter.value }
        #expect(!reader.active)
    }

    @Test func revokesPendingHistoryOnTokenChange() async throws {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        let reader = try makeReader(session, .history)
        let gate = Gate()
        server.holdPosts("c-dev", gate: gate)
        let pending = Task { try await reader.read(.messages, arguments: channel) }
        #expect(await eventually { server.transport.count("GET", "channels/c-dev/posts") > 0 })
        session.updateToken(nil)
        await gate.open()
        await #expect(throws: AgentToolError.self) { try await pending.value }
        #expect(!reader.active)
    }

    @Test func mentionsOnlyAndChannelArchive() async throws {
        let session = await MockServer().startedSession()
        defer { session.stop() }
        session.now = { Date(timeIntervalSince1970: 1) }
        let reader = try #require(AgentReader(session: session, serverName: "Demo", channels: ["c-dev"],
                                              mode: .triggered, mentions: true))
        for (index, message) in ["@channel", "@alice-dev", "@alice.dev", "ask @alice."].enumerated() {
            session.apply(Fixtures.posted(post("a\(index)", message)))
        }
        let result = try await reader.read(.newMessages, arguments: [:])
        #expect(texts(result) == ["ask @alice."])
        session.apply(Fixtures.wsEvent("channel_deleted", data: ["channel_id": "c-dev", "delete_at": 123]))
        #expect(!reader.active)
        #expect(session.agentReader == nil)
    }

    @Test func validatesScopeAndArguments() async throws {
        let session = await MockServer().startedSession()
        defer { session.stop() }
        #expect(AgentReader(session: session, serverName: "A", channels: [], mode: .history) == nil)
        #expect(AgentReader(session: session, serverName: "A", channels: ["other"], mode: .newMessages) == nil)
        #expect(AgentReader(session: session, serverName: "A", channels: ["c-dev"], mode: .triggered, keywords: [" "]) == nil)
        #expect(!AgentTool.wait.accepts(["cursor": .number(-1)]))
        #expect(!AgentTool.wait.accepts(["cursor": .number(1.2)]))
        #expect(!AgentTool.wait.accepts(["cursor": .string("0")]))
        #expect(!AgentTool.messages.accepts(["extra": .bool(true), "channel_id": .string("c-dev")]))
        #expect(!AgentTool.thread.accepts(["channel_id": .string("c-dev"), "thread_id": .string("../a")]))
        #expect(!AgentTool.search.accepts(channel))
    }

    @Test func protocolNegotiationDiscoveryAndCalls() async throws {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        let reader = try makeReader(session, .history)
        func rpc(_ text: String) async throws -> JSONObject {
            let (status, data) = await reader.handle(method: "POST", path: "/mcp", body: Data(text.utf8))
            #expect(status == 200)
            return try JSONDecoder().decode(JSONObject.self, from: data)
        }
        let hello = try await rpc(#"{"id":"abc","jsonrpc":"2.0","method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#)
        #expect(hello["id"] == .string("abc"))
        #expect(hello["result"]?["protocolVersion"] == .string("2025-06-18"))
        let ready = await reader.handle(method: "POST", path: "/mcp", body: Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8))
        #expect(ready.0 == 202 && ready.1.isEmpty)
        let listing = try await rpc(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)
        #expect(listing["result"]?["tools"]?.arrayValue?.count == 7)
        let call = try await rpc(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_channels"}}"#)
        #expect(call["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue?.contains("Development") == true)
        let denied = try await rpc(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"send_message"}}"#)
        #expect(denied["error"]?["code"] == .number(-32602))
        #expect(try await rpc("bad")["error"]?["code"] == .number(-32700))
        #expect(try await rpc("{}")["error"]?["code"] == .number(-32600))
        #expect(try await rpc(#"{"jsonrpc":"2.0","id":2,"method":"write"}"#)["error"]?["code"] == .number(-32601))
        server.transport.on("GET", "channels/c-dev/posts", .error(403, message: "private"))
        let failed = try await rpc(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"get_messages","arguments":{"channel_id":"c-dev"}}}"#)
        #expect(failed["result"]?["isError"] == .bool(true))
        #expect(failed["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue?.contains("private") == false)
    }
}
