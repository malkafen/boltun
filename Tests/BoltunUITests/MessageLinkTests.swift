import Foundation
import Testing
@testable import BoltunKit
@testable import BoltunUI

@MainActor
struct MessageLinkTests {
    @Test func webRoutesRespectTheServerOriginAndBasePath() throws {
        let server = try #require(URL(string: "https://chat.example.org/mm"))
        func route(_ path: String) -> DeepLinkRoute? {
            URL(string: path).flatMap { DeepLink.messageRoute(for: $0, on: server) }
        }
        #expect(route("https://chat.example.org/mm/team/pl/p?from=chat") == .permalink(team: "team", postId: "p"))
        #expect(route("https://chat.example.org/mm/team/threads/p") == .thread(team: "team", rootId: "p"))
        #expect(route("https://chat.example.org/mm/team/messages/@sam") == .direct(team: "team", username: "sam"))
        #expect(route("https://chat.example.org/mm/team/messages/group") == .groupMessage(team: "team", name: "group"))
        for path in ["https://chat.example.org/team/pl/p", "https://other.example.org/mm/team/pl/p",
                     "http://chat.example.org/mm/team/pl/p", "https://chat.example.org:8443/mm/team/pl/p",
                     "https://chat.example.org/mm/api/v4/files", "https://chat.example.org/mm/team/pl/foo/bar",
                     "https://chat.example.org/mm/team/pl/foo%2Fbar", "https://chat.example.org/mm/team/pl/..",
                     "https://sam@chat.example.org/mm/team/pl/p", "https://chat.example.org/mm/team"] {
            #expect(route(path) == nil)
        }
    }

    @Test func copiedPermalinksAndChannelLinksStayInBoltun() async throws {
        let workspace = Fixture.workspace()
        var opened: [URL] = []
        workspace.openExternal = { opened.append($0) }
        let post = try #require(workspace.session.posts["p1"])
        let channel = try #require(workspace.session.channels["secret"])
        await workspace.handle(link: try #require(URL(string: workspace.link(for: post))))
        #expect(workspace.highlightedPostId == post.id)
        await workspace.handle(link: try #require(URL(string: workspace.link(for: channel))))
        #expect(workspace.session.currentChannelId == channel.id)
        #expect(opened.isEmpty)
        let other = try #require(URL(string: "http://mm.test/engineering/channels/unknown"))
        await workspace.handle(link: other)
        #expect(opened == [other])
    }

    @Test func channelsLoadTheirTeamAndMatchOnlyURLNames() async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let channel = try #require(workspace.session.channels["design-general"])
        let member = try #require(workspace.session.members[channel.id])
        let path = "users/me/teams/t2/channels"
        transport.on("GET", path, value: [channel])
        transport.on("GET", path + "/members", value: [member])
        transport.on("GET", path + "/categories", json: #"{"categories":[],"order":[]}"#)
        workspace.session.channels[channel.id] = nil
        workspace.session.members[channel.id] = nil
        let link = try #require(URL(string: workspace.link(for: channel)))
        await workspace.handle(link: link)
        #expect(workspace.session.currentChannelId == channel.id)
        #expect(workspace.session.currentTeamId == "t2")
        #expect(await workspace.session.openJoinedChannel(teamName: "design", name: channel.displayName, group: false) == false)
        #expect(await workspace.session.openJoinedChannel(teamName: "design", name: channel.name, group: true) == false)
    }

    @Test func threadLinksOpenThePane() async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        transport.on("GET", "posts/p1/thread", value: PostList(order: ["p1", "p3"], posts: workspace.session.posts))
        await workspace.handle(link: try #require(URL(string: "http://mm.test/engineering/threads/p1")))
        #expect(workspace.threadRootId == "p1")
        #expect(workspace.highlightedPostId == "p1")
    }
}
