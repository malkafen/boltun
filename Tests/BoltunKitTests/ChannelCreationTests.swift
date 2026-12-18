import Foundation
import Testing
@testable import BoltunKit

@MainActor @Suite struct ChannelCreationTests {
    private func request(_ name: String = "updates", displayName: String = "Updates", purpose: String = "", isPrivate: Bool = false) -> ChannelCreation {
        ChannelCreation(teamId: "t1", displayName: displayName, name: name, purpose: purpose, isPrivate: isPrivate)
    }

    @Test func validatesIdentifiersAndUnicodeScalarLimits() {
        for name in ["", "starting space", "-test", "_test", "test!", "a/b", "💬", String(repeating: "x", count: 65),
                     String(repeating: "a", count: 40), String(repeating: "b", count: 26) + "__" + String(repeating: "c", count: 26)] {
            #expect(request(name).validationError != nil)
        }
        for name in ["a", "4", "my-project", "2_0", String(repeating: "x", count: 64)] {
            #expect(request(name).validationError == nil)
        }
        #expect(request(displayName: " \n").validationError != nil)
        #expect(request(displayName: String(repeating: "e\u{301}", count: 33)).validationError != nil)
        #expect(request(displayName: String(repeating: "👋", count: 64)).validationError == nil)
        #expect(request(purpose: String(repeating: "a", count: 250)).validationError == nil)
        #expect(request(purpose: String(repeating: "a", count: 251)).validationError != nil)
    }

    @Test func suggestsEditableURLs() {
        #expect(ChannelCreation.suggestedName(for: "  Café & Project 2  ") == "cafe-project-2")
        #expect(ChannelCreation.suggestedName(for: "💬") == "")
        #expect(ChannelCreation.suggestedName(for: String(repeating: "Z", count: 80)).count == 64)
    }

    @Test(arguments: [true, false])
    func createsAndOpensWithoutJoiningTwice(isPrivate: Bool) async throws {
        let server = MockServer()
        let type = isPrivate ? "P" : "O"
        server.transport.on("POST", "channels", object: Fixtures.channel("new", team: "t1", type: type, name: "updates", display: "Team Updates"), status: 201)
        server.transport.on("GET", "channels/new/posts", object: Fixtures.postList([]))
        let session = await server.startedSession()
        defer { session.stop() }
        let draft = request(" UPDATES ", displayName: " Team Updates ", purpose: " Goal ", isPrivate: isPrivate)
        let channel = try await session.createChannel(draft)
        let body = try #require(server.transport.last("POST", "channels")?.jsonBody as? [String: String])
        #expect(body == ["team_id": "t1", "name": "updates", "display_name": "Team Updates", "purpose": "Goal", "type": type])
        #expect(channel.type.rawValue == type)
        #expect(session.currentChannelId == "new")
        #expect(session.members["new"]?.userId == session.myId)
        #expect(session.sidebar.flatMap(\.channelIds).contains("new"))
        #expect(server.transport.count("POST", "channels/new/members") == 0)
    }

    @Test func rejectsInvalidRequestsAndMismatchedResponses() async {
        let server = MockServer()
        let session = await server.startedSession()
        defer { session.stop() }
        await #expect(throws: APIError.self) { try await session.createChannel(request("!")) }
        #expect(server.transport.count("POST", "channels") == 0)
        server.transport.on("POST", "channels", object: Fixtures.channel("wrong", team: "t2", name: "updates"))
        await #expect(throws: APIError.self) { try await session.createChannel(request()) }
        #expect(session.channels["wrong"] == nil)
        #expect(session.currentChannelId == "c-town")
    }

    @Test(arguments: ["channel", "team", "account", "stop", "membership"])
    func slowResponseNeverOverridesLaterNavigationOrCredentials(_ action: String) async throws {
        let server = MockServer()
        let gate = Gate()
        let result = FakeResponse.object(Fixtures.channel("new", team: "t1", name: "updates"))
        server.transport.on("POST", "channels") { _ in
            await gate.wait()
            return result
        }
        let session = await server.startedSession()
        defer { session.stop() }
        let task = Task { try await session.createChannel(request()) }
        #expect(await eventually { server.transport.count("POST", "channels") == 1 })
        switch action {
        case "team": await session.selectTeam("t2")
        case "channel": await session.selectChannel("c-dev")
        case "stop": session.stop()
        case "membership": session.removeChannelMembership("new")
        default: session.updateToken("next")
        }
        let previous = session.currentChannelId
        await gate.open()
        if action == "stop" || action == "account" {
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(session.channels["new"] == nil)
        } else {
            #expect(try await task.value.id == "new")
            if action == "membership" {
                #expect(session.members["new"] == nil)
            } else {
                #expect(session.members["new"] != nil)
            }
        }
        #expect(session.currentChannelId == previous)
    }
}
