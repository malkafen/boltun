import AppKit
import BoltunMarkup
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

    @Test func pinnedPreviewsKeepLinksAndMentionsWithoutFetchingImages() throws {
        let workspace = Fixture.workspace()
        var post = Fixture.townPosts()[6]
        post.message = "**Checkout** @alice\n\n> [notes](https://example.com)\n\n![diagram](https://example.com/a.png)"
        let row = SearchResultRow(workspace: workspace, post: post, closePins: {})
        let block = try #require(row.previewBlocks.first)
        guard case .paragraph(let text) = block else {
            Issue.record("Expected a compact pinned preview")
            return
        }
        #expect(String(text.characters) == "Checkout @alice notes diagram")
        #expect(text.runs.compactMap { $0.link?.absoluteString } == ["boltun-mention://alice", "https://example.com", "https://example.com/a.png"])
        #expect(row.attachments.map(\.name) == ["screenshot.png", "quarterly-report.pdf"])
    }

    @Test func compactPreviewLimitsLongMessagesAndPreservesNestedText() {
        let text = SearchResultRow.compactText([
            .list(ordered: false, start: 1, items: [[.paragraph("one")]]),
            .table(header: ["two"], rows: [["three"]]), .thematicBreak, .code(language: nil, code: "four")
        ])
        #expect(String(text.characters) == "one two three four")
        let long = SearchResultRow.compactText([.paragraph(AttributedString(String(repeating: "a", count: 500)))])
        #expect(long.characters.count == 201)
        #expect(long.characters.last == "…")
        let local = SearchResultRow.compactText([.image(url: URL(fileURLWithPath: "/tmp/test"), alt: "diagram")])
        #expect(local == AttributedString("diagram"))
    }

    @Test func searchAndPinnedPreviewsConcealBurnOnReadTextAndFiles() async {
        let workspace = Fixture.workspace()
        var post = Fixture.townPosts()[6]
        post.type = PostType.burnOnRead
        post.message = "Do not display"
        let search = SearchResultRow(workspace: workspace, post: post)
        let pinned = SearchResultRow(workspace: workspace, post: post, closePins: {})
        for row in [search, pinned] {
            #expect(row.previewBlocks == [.paragraph("Burn-on-read message")])
            #expect(row.attachments.isEmpty)
            await row.preview(post.metadata.files[0])
            #expect(workspace.previewFile == nil)
        }
    }

    @Test func pinnedAuthorAndMentionAreIndependentOfSearchAndSavedResults() async {
        let workspace = Fixture.workspace()
        let post = Fixture.townPosts()[4]
        let result = SearchResultRow(workspace: workspace, post: post)
        let pinned = SearchResultRow(workspace: workspace, post: post, closePins: {})
        workspace.rightPane = .search
        #expect(result.anchor(.name) == ProfileAnchor(surface: .search, kind: .name, id: post.id))
        #expect(pinned.anchor(.avatar) == ProfileAnchor(surface: .pinned, kind: .avatar, id: post.id))
        workspace.rightPane = .savedPosts
        #expect(result.anchor(.name).surface == .saved)
        await workspace.showMentionProfile(name: "alice", anchor: pinned.anchor(.mention), channelId: post.channelId, point: nil)
        #expect(workspace.profileBinding(for: pinned.anchor(.mention)).wrappedValue)
        #expect(!workspace.profileBinding(for: result.anchor(.mention)).wrappedValue)
        #expect(workspace.highlightedPostId == nil)
    }

    @Test func previewUsesOnlyThePostGalleryAndDoesNotJump() async {
        let workspace = Fixture.workspace()
        let post = Fixture.townPosts()[6]
        var closed = false
        let pinned = SearchResultRow(workspace: workspace, post: post, closePins: { closed = true })
        await pinned.preview(post.metadata.files[0])
        #expect(closed)
        #expect(workspace.previewGallery.map(\.id) == ["f-img"])
        #expect(workspace.highlightedPostId == nil)
    }

    @Test func jumpClosesThePinListAndHighlightsTheMessage() async {
        let workspace = Fixture.workspace()
        let post = Fixture.townPosts()[8]
        var closed = false
        SearchResultRow(workspace: workspace, post: post, closePins: { closed = true }).jump()
        #expect(closed)
        #expect(await eventually { workspace.highlightedPostId == post.id })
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
