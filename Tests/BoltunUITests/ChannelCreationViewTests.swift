import SwiftUI
import Testing
@testable import BoltunKit
@testable import BoltunUI

@MainActor @Suite struct ChannelCreationViewTests {
    @Test func browseRowOpensJoinedChannelsAndOnlyExpandsUnjoinedChannels() async {
        let channel = Fixture.channels()[0]
        var expandedId: String?
        let binding = Binding<String?>(get: { expandedId }, set: { expandedId = $0 })
        var opened = 0
        var joined = 0
        let row = BrowseChannelRow(channel: channel, joined: false, expandedId: binding, view: { opened += 1 }, join: { joined += 1 })
        row.select()
        #expect(row.expanded)
        #expect(expandedId == channel.id)
        let image = await MainSnapshot.render(row.padding().background(Theme.content), size: CGSize(width: 440, height: 120))
        #expect(MainSnapshot.distinctColors(image, samples: 80) > 3)
        row.select()
        #expect(!row.expanded)
        #expect(opened == 0)
        #expect(joined == 0)
        let member = BrowseChannelRow(channel: channel, joined: true, expandedId: binding, view: { opened += 1 }, join: { joined += 1 })
        member.select()
        #expect(opened == 1)
        #expect(!member.expanded)
        #expect(joined == 0)
    }

    @Test func editableSuggestionResetAndValidation() async throws {
        let session = Fixture.session()
        let model = ChannelCreationModel(team: try #require(session.currentTeam), session: session)
        #expect(!model.canCreate)
        model.displayName = "First Project"
        #expect(model.name == "first-project")
        model.editName("MY_project")
        model.displayName = "Second Project"
        #expect(model.name == "my_project")
        model.editName("/bad")
        #expect(!model.canCreate)
        model.resetName()
        #expect(model.name == "second-project")
        #expect(model.canCreate)
        model.isPrivate = true
        model.purpose = "Updates"
        let workspace = Workspace(session: session, serverURL: Fixture.serverURL)
        let view = BrowseChannelsSheet(workspace: workspace, creation: model)
        let image = await MainSnapshot.render(view, size: CGSize(width: 520, height: 480))
        #expect(MainSnapshot.distinctColors(image, samples: 80) > 3)
        session.currentTeamId = "t2"
        #expect(!model.canCreate)
        #expect(!(await model.create()))
    }

    @Test func failureKeepsFormForRetry() async throws {
        let transport = Fixture.transport()
        transport.on("POST", "channels", status: 403, json: #"{"message":"Not allowed"}"#)
        let session = Fixture.session(transport: transport)
        let model = ChannelCreationModel(team: try #require(session.currentTeam), session: session)
        model.displayName = "Updates"
        model.purpose = "News"
        #expect(!(await model.create()))
        #expect(model.error == "Not allowed")
        #expect(model.displayName == "Updates")
        #expect(model.purpose == "News")
        #expect(model.canCreate)
        #expect(session.lastError == nil)
        model.isPrivate = true
        #expect(model.error == nil)
        transport.on("POST", "channels", value: Channel(id: "new", teamId: "t1", type: .private, name: "updates"))
        transport.on("GET", "channels/new/posts", value: PostList())
        #expect(await model.create())
        #expect(session.currentChannelId == "new")
        #expect(!model.submitting)
    }

    @Test func doubleClickAndLateErrorsAreIgnoredAfterTokenChange() async throws {
        let transport = Fixture.transport()
        transport.on("POST", "channels", status: 401, json: #"{"message":"Expired"}"#)
        let gate = GatedTransport(transport, method: "POST", path: "channels")
        let session = ServerSession(serverId: UUID(), client: APIClient(baseURL: Fixture.serverURL, transport: gate))
        Fixture.populate(session)
        let model = ChannelCreationModel(team: try #require(session.currentTeam), session: session)
        model.displayName = "Updates"
        let first = Task { await model.create() }
        #expect(await eventually { gate.waitingCount == 1 })
        #expect(!model.canCreate)
        #expect(!(await model.create()))
        session.updateToken("next")
        gate.releaseOne()
        #expect(!(await first.value))
        #expect(model.error == nil)
        #expect(session.connection == .connected)
        #expect(transport.requests("POST", "channels").count == 1)
    }
}
