import AppKit
import Testing
@testable import BoltunKit
@testable import BoltunUI

@Suite @MainActor struct PinnedPostsViewTests {
    @Test func pinBadgeStaysVisibleBetweenMessagesFromTheSameAuthor() {
        let posts = Fixture.townPosts()
        var second = posts[2]
        #expect(TimelineBuilder.canGroup(second, after: posts[1]))
        second.isPinned = true
        #expect(!TimelineBuilder.canGroup(second, after: posts[1]))
        var third = posts[2]
        third.id = "third"
        #expect(!TimelineBuilder.canGroup(third, after: second))
    }

    @Test func previewsHideBurnOnReadContentAndIncludeFileNames() {
        var post = Fixture.townPosts()[6]
        post.message = "**Checkout**\nnext"
        #expect(PinnedPostRow.preview(post) == "Checkout next")
        post.message = ""
        #expect(PinnedPostRow.preview(post) == "screenshot.png")
        post.type = PostType.burnOnRead
        post.message = "Do not display"
        #expect(PinnedPostRow.preview(post) == "Burn-on-read message")
    }

    @Test func popoverFetchesPinsOnAppearance() async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let post = try #require(workspace.session.posts["p8"])
        transport.on("GET", "channels/town/pinned", value: PostList(order: [post.id], posts: [post.id: post]))
        let popover = PinnedPostsPopover(workspace: workspace, channelId: "town") {}
        let rep = await MainSnapshot.render(popover, size: CGSize(width: 380, height: 360))
        #expect(transport.requests("GET", "channels/town/pinned").count == 1)
        #expect(MainSnapshot.distinctColors(rep, samples: 60) > 4)
    }

    @Test func pinsBeyondHistoryOpenInAThreadWithoutChangingTheChannelTimeline() async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let old = Post(id: "old", isPinned: true, userId: "bob", channelId: "town", message: "Older post")
        let list = PostList(order: [old.id], posts: [old.id: old])
        transport.on("GET", "channels/town/pinned", value: list)
        transport.on("GET", "posts/old/thread", value: list)
        let history = workspace.session.timelines["town"]
        _ = try await workspace.session.loadPinnedPosts(channelId: "town")
        await workspace.highlight(postId: old.id, fallbackToThread: true)
        #expect(workspace.threadRootId == old.id)
        #expect(workspace.highlightedPostId == old.id)
        #expect(workspace.scrollRequest == nil)
        #expect(workspace.session.timelines["town"] == history)
    }

    @Test func failedThreadFallbackDoesNotHighlightAnUnavailablePost() async {
        let workspace = Fixture.workspace()
        workspace.session.timelines["town"]?.postIds.removeAll { $0 == "p8" }
        await workspace.highlight(postId: "p8", fallbackToThread: true)
        #expect(workspace.session.lastError != nil)
        #expect(workspace.highlightedPostId == nil)
        #expect(workspace.scrollRequest == nil)
    }

    @Test func jumpToPinnedReplyOpensThreadAndHighlightsTheReply() async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        workspace.session.collapsedThreads = true
        let root = try #require(workspace.session.posts["p1"])
        let reply = Post(id: "older", createAt: 2, isPinned: true, userId: "bob", channelId: "town", rootId: root.id, message: "Older reply")
        transport.on("GET", "channels/town/pinned", value: PostList(order: [reply.id], posts: [reply.id: reply]))
        transport.on("GET", "posts/p1/thread", value: PostList(order: [root.id, reply.id], posts: [root.id: root, reply.id: reply]))
        let ids = try await workspace.session.loadPinnedPosts(channelId: "town")
        let target = try #require(ids.first)
        await workspace.highlight(postId: target, fallbackToThread: true)
        #expect(workspace.threadRootId == root.id)
        #expect(workspace.highlightedPostId == reply.id)
        #expect(workspace.scrollRequest?.target == .post(root.id))
    }
}
