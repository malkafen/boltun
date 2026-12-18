import Foundation
import Testing
@testable import BoltunKit

@Suite @MainActor struct GroupMessageTests {
    @Test func createsAndSelectsNewGroup() async {
        let server = MockServer()
        server.transport.on("POST", "channels/group", object: Fixtures.channel("new", team: "", type: "G", name: "group"))
        server.transport.on("GET", "channels/new/members/me", object: Fixtures.member("new", user: "me1"))
        server.transport.on("GET", "channels/new/posts", object: Fixtures.postList([]))
        let session = await server.startedSession()
        defer { session.stop() }
        #expect(await session.openGroup(recipientIds: ["u2", "u3"]))
        #expect(server.transport.last("POST", "channels/group")?.jsonBody as? [String] == ["me1", "u2", "u3"])
        #expect(session.currentChannelId == "new")
        #expect(session.currentTeamId == "t1")
        #expect(session.sidebar.contains { $0.channelIds.contains("new") })
    }

    @Test func restoresHiddenGroup() async {
        let server = MockServer()
        server.transport.on("POST", "channels/group", object: Fixtures.channel("c-gm", team: "", type: "G", name: "gmhash"))
        server.transport.on("PUT", "users/me1/preferences", .ok)
        let session = await server.startedSession()
        defer { session.stop() }
        session.applyPreferences([Preference(userId: "me1", category: PreferenceCategory.groupChannelShow, name: "c-gm", value: "false")])
        #expect(await session.openGroup(recipientIds: ["u2", "u3"]))
        #expect(!session.hiddenDirectChannelIds.contains("c-gm"))
        #expect(server.transport.count("PUT", "users/me1/preferences") == 1)
    }

    @Test func invalidRecipientsAndPermissionErrorsLeaveConversationAlone() async {
        let server = MockServer()
        server.transport.on("POST", "channels/group", .error(403, message: "Not allowed"))
        let session = await server.startedSession()
        defer { session.stop() }
        for ids in [["u2"], ["u2", "u2"], ["u2", "me1"], ["", "u3"], (1...8).map(String.init)] {
            #expect(!(await session.openGroup(recipientIds: ids)))
        }
        #expect(server.transport.count("POST", "channels/group") == 0)
        #expect(!(await session.openGroup(recipientIds: ["u2", "u3"])))
        #expect(session.lastError == "Not allowed")
        #expect(session.currentChannelId == "c-town")
    }

    @Test func mismatchedMembershipCannotOpenAGroup() async {
        let server = MockServer()
        server.transport.on("POST", "channels/group", object: Fixtures.channel("new", team: "", type: "G", name: "group"))
        server.transport.on("GET", "channels/new/members/me", object: Fixtures.member("new", user: "u3"))
        let session = await server.startedSession()
        defer { session.stop() }
        #expect(!(await session.openGroup(recipientIds: ["u2", "u3"])))
        #expect(session.currentChannelId == "c-town")
        #expect(session.members["new"] == nil)
    }

    @Test func delayedGroupDoesNotChangeNewSelection() async {
        let server = MockServer()
        let gate = Gate()
        server.hold("POST", "channels/group", gate: gate) { _ in
            .object(Fixtures.channel("new", team: "", type: "G", name: "group"))
        }
        let session = await server.startedSession()
        defer { session.stop() }
        let task = Task { await session.openGroup(recipientIds: ["u2", "u3"]) }
        #expect(await eventually { server.transport.count("POST", "channels/group") == 1 })
        await session.selectChannel("c-dev")
        await gate.open()
        #expect(await task.value == false)
        #expect(session.currentChannelId == "c-dev")
    }
}
