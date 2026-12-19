import Testing
@testable import BoltunKit
@testable import BoltunUI

@Suite @MainActor struct SearchHistoryTests {
    @Test func olderResultsStayActionableAfterHistoryEviction() async {
        let transport = Fixture.transport()
        let post = Post(id: "match", createAt: 1, userId: "alice", channelId: "secret", message: "found")
        let results = PostSearchResults(order: [post.id], posts: [post.id: post])
        transport.on("POST", "teams/t1/posts/search", value: results)
        transport.on("GET", "channels/secret/posts", value: PostList())
        transport.on("GET", "posts/match/thread", value: PostList(order: [post.id], posts: [post.id: post]))
        let workspace = Fixture.workspace(transport: transport)
        workspace.searchQuery = "found"
        await workspace.search()
        workspace.session.trimInactiveHistory()
        #expect(workspace.searchResults.map(\.id) == [post.id])
        #expect(workspace.session.posts[post.id] != nil)
        await workspace.jump(to: post)
        #expect(workspace.highlightedPostId == post.id)
        #expect(workspace.threadRootId == post.id)
    }

    @Test func oldFileResultsOpenInAThreadWhenTheMessageIsOutsideLoadedPages() async {
        let transport = Fixture.transport()
        let post = Post(id: "older", createAt: 1, userId: "alice", channelId: "town", message: "Report")
        let file = FileInfo(id: "file", postId: post.id, name: "report.pdf")
        transport.on("GET", "posts/older", value: post)
        transport.on("GET", "channels/town/posts", value: PostList())
        transport.on("GET", "posts/older/thread", value: PostList(order: [post.id], posts: [post.id: post]))
        let workspace = Fixture.workspace(transport: transport)
        workspace.rightPane = .channelFiles("town")
        await workspace.openInChannel(file)
        #expect(workspace.threadRootId == post.id)
        #expect(workspace.highlightedPostId == post.id)
        #expect(workspace.scrollRequest == nil)
    }

    @Test func onlyTheLatestSearchSurvivesHistoryTrimming() async {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let session = workspace.session
        for id in ["old", "recent"] {
            let post = Post(id: id, userId: "alice", channelId: "secret", message: id)
            transport.on("POST", "teams/t1/posts/search", value: PostSearchResults(order: [id, id], posts: [id: post]))
            workspace.searchQuery = id
            await workspace.search()
        }
        session.trimInactiveHistory()
        #expect(session.posts["old"] == nil)
        #expect(workspace.searchResults.map(\.id) == ["recent"])
        session.updateToken("replacement")
        #expect(workspace.searchResults.isEmpty)
    }

    @Test func searchWithoutATeamClearsResultsAndInvalidatesPendingQueries() async {
        let routed = Fixture.transport()
        let path = "teams/t1/posts/search"
        let post = Fixture.townPosts()[1]
        routed.on("POST", path, value: PostSearchResults(order: [post.id], posts: [post.id: post]))
        let gate = GatedTransport(routed, method: "POST", path: path)
        let workspace = ConversationIsolationTests().gatedWorkspace(gate)
        let session = workspace.session
        let pending = Task { await session.search("morning") }
        #expect(await eventually { gate.waitingCount == 1 })
        session.searchResultIds = ["p2"]
        session.currentTeamId = nil
        workspace.searchQuery = "new search"
        await workspace.search()
        #expect(workspace.searchResults.isEmpty)
        gate.releaseOne()
        _ = await pending.value
        #expect(workspace.searchResults.isEmpty)
        #expect(!workspace.isSearching)
        session.currentTeamId = "t1"
        session.searchResultIds = ["p1"]
        _ = await session.search("   ")
        #expect(workspace.searchResults.isEmpty)
    }

    @Test func searchFollowsEditsAndRemovesDeletedMessages() async {
        let transport = Fixture.transport()
        let post = Fixture.townPosts()[6]
        transport.on("POST", "teams/t1/posts/search", value: PostSearchResults(order: [post.id], posts: [post.id: post]))
        let workspace = Fixture.workspace(transport: transport)
        workspace.searchQuery = "files"
        await workspace.search()
        workspace.session.posts[post.id]?.message = "Updated"
        #expect(workspace.searchResults.first?.message == "Updated")
        workspace.session.removePost(post.id)
        #expect(workspace.searchResults.isEmpty)
        await workspace.search()
        #expect(workspace.searchResults.isEmpty)
        #expect(workspace.session.posts[post.id] == nil)
    }
}
