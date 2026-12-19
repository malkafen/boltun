import AppKit
import BoltunKit
import SwiftUI
import Testing
@testable import BoltunUI

@MainActor
struct AgentAccessTests {
    @Test func settingsRequireExplicitSelection() async throws {
        _ = NSApplication.shared
        let harness = await Harness.connected([Harness.server(), Harness.server("Beta", port: 8066)])
        defer { harness.model.stopAll() }
        let settings = AgentAccessSettings(model: harness.model)
        #expect(settings.address == "127.0.0.1")
        #expect(settings.mode == .newMessages)
        #expect(settings.validation != nil)
        #expect(!settings.includeDirect)
        await settings.start()
        #expect(!settings.running)
        settings.channelIds = ["c1"]
        settings.mode = .triggered
        settings.mentions = false
        #expect(settings.validation != nil)
        settings.triggers = " , disk full, alert "
        #expect(settings.keywords == ["disk full", "alert"])
        #expect(settings.validation == nil)
        settings.port = "70000"
        #expect(settings.validation != nil)
        settings.port = "0"
        settings.address = "0.0.0.0"
        #expect(settings.validation != nil)
        settings.address = "192.0.2.5"
        #expect(settings.validation != nil)
        settings.trustedNetwork = true
        #expect(settings.validation == nil)
        settings.triggers = "disk full, alert"
        settings.filter = "Town"
        #expect(Render.png(AgentSettingsView(settings: settings), size: CGSize(width: 600, height: 860), name: "agent-trigger") != nil)
        await settings.session?.openDirect(userId: "u2")
        #expect(!settings.channels.contains { $0.id == "dm1" })
        settings.includeDirect = true
        #expect(settings.channels.contains { $0.id == "dm1" })
        settings.channelIds.insert("dm1")
        settings.includeDirect = false
        #expect(settings.channelIds == ["c1"])
        settings.includeDirect = true
        settings.serverId = harness.model.servers.last?.id
        #expect(settings.channelIds.isEmpty && !settings.includeDirect && settings.filter.isEmpty)
    }

    @Test func invitationExercisesAllModesOverHTTP() async throws {
        _ = NSApplication.shared
        let harness = await Harness.connected()
        let pasteboard = NSPasteboard.withUniqueName()
        let settings = AgentAccessSettings(model: harness.model, pasteboard: pasteboard)
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        let client = URLSession(configuration: config)
        defer {
            settings.stop()
            client.invalidateAndCancel()
            pasteboard.releaseGlobally()
            harness.model.stopAll()
        }
        settings.port = "0"
        settings.channelIds = ["c1"]
        let session = try #require(settings.session)
        session.isAppActive = { false }
        var previous = ""
        for mode in AgentMode.allCases {
            settings.mode = mode
            settings.triggers = "ALERT"
            await settings.start()
            try #require(settings.running && settings.copied && settings.error == nil)
            let link = try #require(pasteboard.string(forType: .string).flatMap(URL.init(string:)))
            let secret = try #require(link.fragment)
            #expect(secret != previous && !secret.isEmpty)
            let (guide, _) = try await client.data(from: link)
            let text = String(decoding: guide, as: UTF8.self)
            #expect(text.contains("Authorization: Bearer") && !text.contains(secret))
            let endpoint = try #require(URL(string: "/mcp", relativeTo: link)?.absoluteURL)
            func send(_ json: String, credential: String) async throws -> (Int, String) {
                var request = URLRequest(url: endpoint)
                request.httpMethod = "POST"
                request.setValue("Bearer \(credential)", forHTTPHeaderField: "Authorization")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
                request.httpBody = Data(json.utf8)
                let (data, response) = try await client.data(for: request)
                return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
            }
            let listing = #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#
            let rejected = try await send(listing, credential: previous)
            #expect(rejected.0 == 401)
            previous = secret
            let tools = try await send(listing, credential: secret)
            #expect(tools.0 == 200)
            #expect(tools.1.contains("get_thread") == (mode == .history))
            #expect(tools.1.contains("wait_for_messages") == (mode != .history))
            let history = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"get_messages","arguments":{"channel_id":"c1"}}}"#
            let response = try await send(history, credential: secret)
            if mode == .history {
                #expect(response.1.contains("hello"))
            } else {
                #expect(response.1.contains("-32602") && !response.1.contains("hello"))
                for message in ["ordinary", "alert"] {
                    let post = Post(id: UUID().uuidString, createAt: Date().mattermostMillis + 100, userId: "me", channelId: "c1", message: message)
                    let data = try JSONEncoder().encode(post)
                    session.apply(WebSocketEvent(event: "posted", data: ["post": .string(String(decoding: data, as: UTF8.self))]))
                }
                let live = try await send(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_new_messages"}}"#, credential: secret)
                #expect(live.1.contains("alert"))
                #expect(live.1.contains("ordinary") == (mode == .newMessages))
                #expect(!live.1.contains("hello"))
            }
            settings.copyLink()
            if mode == .history {
                pasteboard.clearContents()
                pasteboard.setString("unrelated", forType: .string)
                session.stop()
                #expect(pasteboard.string(forType: .string) == "unrelated")
            } else {
                settings.stop()
                #expect(pasteboard.string(forType: .string) == nil)
            }
            #expect(!settings.running && settings.expires == nil)
        }
    }

    @Test func linkExpires() async throws {
        _ = NSApplication.shared
        let harness = await Harness.connected()
        let pasteboard = NSPasteboard.withUniqueName()
        let settings = AgentAccessSettings(model: harness.model, pasteboard: pasteboard)
        defer {
            settings.stop()
            pasteboard.releaseGlobally()
            harness.model.stopAll()
        }
        settings.port = "0"
        settings.channelIds = ["c1"]
        settings.minutes = 0
        await settings.start()
        #expect(settings.running)
        #expect(await eventually(timeout: 3.0) { !settings.running })
        #expect(pasteboard.string(forType: .string) == nil)
    }
}
