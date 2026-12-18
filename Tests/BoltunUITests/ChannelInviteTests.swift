import AppKit
import SwiftUI
import Testing
@testable import BoltunKit
@testable import BoltunUI

@MainActor @Suite struct ChannelInviteTests {
    let newcomer = User(id: "new", username: "new.person", email: "person@example.com")
    let path = "channels/town/members"

    func make(transport: any HTTPTransport, channelId: String = "town") throws -> ChannelInvite {
        let session = ServerSession(serverId: UUID(), client: APIClient(baseURL: Fixture.serverURL, token: "token", transport: transport))
        Fixture.populate(session)
        session.currentChannelId = channelId
        let workspace = Workspace(session: session, serverURL: Fixture.serverURL)
        let channel = try #require(session.channels[channelId])
        return ChannelInvite(workspace: workspace, channel: channel)
    }

    @Test func teamSearchExcludesExistingMembersAndKeepsCandidatesLocal() async throws {
        let transport = Fixture.transport()
        let invite = try make(transport: transport)
        let session = invite.workspace.session
        session.channelRoster["town"] = ["alice": ChannelMember(channelId: "town", userId: "alice")]
        let inactive = User(id: "inactive", username: "former", deleteAt: 45)
        transport.on("POST", "users/search", value: [Fixture.me, inactive, Fixture.alice, newcomer, newcomer])
        invite.query = " @ "
        await invite.search()
        #expect(transport.requests.isEmpty)
        invite.query = " @new "
        await invite.search()
        #expect(invite.results == [newcomer])
        let request = try #require(transport.requests.first)
        #expect(body(request) as? [String: String] == ["term": "new", "team_id": "t1", "not_in_channel_id": "town"])
        #expect(session.users[newcomer.id] == nil)
        #expect(!invite.searching)
        #expect(await invite.add() == false)
        invite.selection = newcomer.id
        invite.query = "somebody else"
        #expect(invite.selected == nil)
        #expect(invite.results.isEmpty)
        #expect(await invite.add() == false)
        #expect(transport.requests.count == 1)
    }

    @Test(arguments: ["town", "secret"])
    func addsOneMemberWithoutJoiningOrChangingChannels(_ channelId: String) async throws {
        let transport = Fixture.transport()
        let invite = try make(transport: transport, channelId: channelId)
        let workspace = invite.workspace
        let panel = workspace.membersModel(channelId: channelId)
        let session = workspace.session
        let myMemberships = session.members
        let member = ChannelMember(channelId: channelId, userId: newcomer.id)
        let endpoint = "channels/\(channelId)/members"
        transport.on("POST", "users/search", value: [newcomer])
        transport.on("POST", endpoint, status: 201, value: member)
        invite.query = "new"
        await invite.search()
        invite.selection = newcomer.id
        #expect(await invite.add())
        #expect(!invite.adding)
        #expect(invite.error == nil)
        #expect(session.members == myMemberships)
        #expect(session.currentChannelId == channelId)
        #expect(session.users[newcomer.id] == newcomer)
        #expect(session.channelMembership(channelId: channelId, userId: newcomer.id) == member)
        #expect(panel.entries().map(\.id) == [newcomer.id])
        #expect(await eventually { workspace.memberCounts[channelId] == 42 })
        #expect(transport.requests("GET", "channels/\(channelId)/stats").count == 1)
        #expect(await invite.add() == false)
        await invite.search()
        #expect(invite.results.isEmpty)
        let requests = transport.requests("POST", endpoint)
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(body(request) as? [String: String] == ["user_id": newcomer.id])
        session.apply(WebSocketEvent(event: "user_removed", data: ["user_id": .string(newcomer.id)], broadcast: WebSocketBroadcast(channelId: channelId)))
        #expect(panel.entries().isEmpty)
    }

    @Test func slowStatsDoNotBlockClosingTheSheet() async throws {
        let transport = Fixture.transport()
        transport.on("POST", "users/search", value: [newcomer])
        transport.on("POST", path, value: ChannelMember(channelId: "town", userId: newcomer.id))
        let gate = GatedTransport(transport, method: "GET", path: "channels/town/stats")
        let invite = try make(transport: gate)
        invite.query = "new"
        await invite.search()
        invite.selection = newcomer.id
        let add = Task { await invite.add() }
        #expect(await eventually { gate.waitingCount == 1 })
        #expect(!invite.adding)
        invite.workspace.session.updateToken(nil)
        gate.releaseOne()
        #expect(await add.value)
        #expect(await eventually { invite.workspace.memberCountRequests.isEmpty })
        #expect(invite.workspace.memberCounts.isEmpty)
    }

    @Test func unavailableDestinationsNeverSendRequests() async throws {
        let transport = Fixture.transport()
        for id in ["old", "dm-alice", "gm", "design-general"] {
            let invite = try make(transport: transport, channelId: id)
            invite.query = "new"
            #expect(!invite.available)
            await invite.search()
        }
        let invite = try make(transport: transport)
        let session = invite.workspace.session
        session.members["town"] = nil
        #expect(!invite.available)
        session.members["town"] = Fixture.members()["town"]
        session.channels["town"]?.type = .private
        #expect(!invite.available)
        session.channels["town"]?.type = .open
        session.updateToken(nil)
        #expect(!invite.available)
        #expect(transport.requests.isEmpty)
    }

    @Test func forbiddenAndInvalidResponsesStayInTheSheet() async throws {
        let transport = Fixture.transport()
        let invite = try make(transport: transport)
        let session = invite.workspace.session
        let details = #"{"id":"forbidden","message":"sensitive details","status_code":403}"#
        transport.on("POST", "users/search", status: 403, json: details)
        invite.query = "new"
        await invite.search()
        #expect(invite.error == "You don’t have permission to search this team.")
        transport.on("POST", "users/search", value: [newcomer])
        await invite.search()
        invite.selection = newcomer.id
        transport.on("POST", path, status: 403, json: details)
        #expect(await invite.add() == false)
        #expect(invite.error == "You don’t have permission to add this member.")
        transport.on("POST", path, value: ChannelMember(channelId: "wrong", userId: newcomer.id))
        #expect(await invite.add() == false)
        #expect(session.lastError == nil)
        #expect(session.channelRoster.isEmpty)
        #expect(session.users[newcomer.id] == nil)
        #expect(invite.workspace.memberCounts.isEmpty)
        transport.on("POST", path, status: 401, json: "{}")
        #expect(await invite.add() == false)
        #expect(session.connection == .unauthorized)
        #expect(!invite.available)
        #expect(await invite.add() == false)
        #expect(transport.requests("POST", path).count == 3)
    }

    @Test func staleSearchNeverRestoresCandidates() async throws {
        let transport = Fixture.transport()
        transport.on("POST", "users/search", value: [newcomer])
        let gate = GatedTransport(transport, method: "POST", path: "users/search")
        let invite = try make(transport: gate)
        invite.query = "new"
        let search = Task { await invite.search() }
        #expect(await eventually { gate.waitingCount == 1 })
        invite.query = ""
        gate.releaseOne()
        await search.value
        #expect(invite.results.isEmpty)
        #expect(!invite.searching)
    }

    @Test(arguments: ["removed", "account", "membership", "channel", "stop"])
    func duplicateAndStaleSubmissions(_ reason: String) async throws {
        let transport = Fixture.transport()
        transport.on("POST", "users/search", value: [newcomer])
        transport.on("POST", path, value: ChannelMember(channelId: "town", userId: newcomer.id))
        let gate = GatedTransport(transport, method: "POST", path: path)
        let invite = try make(transport: gate)
        let session = invite.workspace.session
        invite.query = "new"
        await invite.search()
        invite.selection = newcomer.id
        let add = Task { await invite.add() }
        #expect(await eventually { gate.waitingCount == 1 })
        #expect(await invite.add() == false)
        #expect(invite.adding)
        switch reason {
        case "removed":
            session.apply(WebSocketEvent(event: "user_removed", data: ["user_id": .string(newcomer.id)], broadcast: WebSocketBroadcast(channelId: "town")))
        case "account": session.updateToken(nil)
        case "membership": session.members["town"] = nil
        case "channel": session.currentChannelId = "offtopic"
        default: session.stop()
        }
        gate.releaseOne()
        #expect(await add.value == false)
        #expect(transport.requests("POST", path).count == 1)
        #expect(session.channelRoster.isEmpty)
        #expect(session.users[newcomer.id] == nil)
        #expect(invite.workspace.memberCounts.isEmpty)
    }

    @Test func changedMembershipAndDeactivationBlockSubmission() async throws {
        let transport = Fixture.transport()
        transport.on("POST", "users/search", value: [newcomer])
        let invite = try make(transport: transport)
        invite.query = "new"
        await invite.search()
        invite.selection = newcomer.id
        let session = invite.workspace.session
        session.channelRoster["town"] = [newcomer.id: ChannelMember(channelId: "town", userId: newcomer.id)]
        #expect(await invite.add() == false)
        session.channelRoster["town"] = nil
        session.users[newcomer.id] = newcomer
        session.users[newcomer.id]?.deleteAt = 1
        #expect(await invite.add() == false)
        #expect(transport.requests("POST", path).isEmpty)
    }

    @Test func privateChannelSheetSearchesExactlyOnce() async throws {
        let transport = Fixture.transport()
        transport.on("POST", "users/search", value: [newcomer])
        let invite = try make(transport: transport, channelId: "secret")
        invite.query = "new"
        let hosting = NSHostingView(rootView: ChannelInviteSheet(invite: invite))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 460, height: 440), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer {
            window.contentView = nil
            window.close()
        }
        hosting.layoutSubtreeIfNeeded()
        #expect(await eventually(timeout: .seconds(10)) { invite.results == [newcomer] })
        hosting.layoutSubtreeIfNeeded()
        #expect(!invite.searching)
        #expect(transport.requests.count == 1)
    }
}
