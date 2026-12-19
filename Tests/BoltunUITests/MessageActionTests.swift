import AppKit
import SwiftUI
import Testing
@testable import BoltunKit
@testable import BoltunUI

@MainActor
struct MessageActionTests {
    func row(_ workspace: Workspace, post: Post, continuation: Bool = false, inThread: Bool = false) -> MessageRow {
        let context = workspace.timelineContext(lastViewedAt: 0, showReplyContext: true)
        let model = TimelineBuilder.row(for: post, previous: nil, continuation: continuation, context: context)
        return MessageRow(model: model, workspace: workspace, inThread: inThread, hovering: true)
    }

    @Test func timestampJumpsToAPostAndToItsReplyInACollapsedThread() async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let session = workspace.session
        session.collapsedThreads = true
        let root = try #require(session.posts["p1"])
        let reply = try #require(session.posts["p3"])
        transport.on("GET", "posts/p1/thread", value: PostList(order: ["p3", "p1"], posts: session.posts))
        await row(workspace, post: root, continuation: true).openTimestamp()
        #expect(workspace.scrollRequest?.target == .post(root.id))
        #expect(workspace.highlightedPostId == root.id)
        await workspace.openThread(rootId: root.id)
        await row(workspace, post: reply, inThread: true).openTimestamp()
        #expect(workspace.threadRootId == root.id)
        #expect(workspace.highlightedPostId == reply.id)
        #expect(workspace.scrollRequest?.target == .post(root.id))
    }

    @Test func threadActionsReturnToTheSourceChannelBeforePresentingResults() async throws {
        let workspace = Fixture.workspace()
        let post = try #require(workspace.session.posts["p8"])
        let view = row(workspace, post: post, inThread: true)
        workspace.rightPane = .thread(post.id)
        workspace.session.currentChannelId = "secret"
        await view.openTimestamp()
        #expect(workspace.session.currentChannelId == post.channelId)
        #expect(workspace.highlightedPostId == post.id)
        workspace.session.currentChannelId = "secret"
        #expect(await view.preparePinnedPosts())
        #expect(workspace.session.currentChannelId == post.channelId)
    }

    @Test func deletedOrPendingTimestampsCannotJump() async throws {
        let workspace = Fixture.workspace()
        let deleted = try #require(workspace.session.posts["p7"])
        var post = try #require(workspace.session.posts["p2"])
        await row(workspace, post: deleted).openTimestamp()
        post.pendingPostId = post.id
        #expect(!row(workspace, post: post).canOpenTimestamp)
        post.pendingPostId = ""
        workspace.session.pendingPostIds.insert(post.id)
        await row(workspace, post: post).openTimestamp()
        #expect(workspace.scrollRequest == nil)
        #expect(workspace.highlightedPostId == nil)
    }

    @Test func savedAndPinnedLabelsOnGroupedPostsOpenListsWithoutChangingThePost() async throws {
        let workspace = Fixture.workspace()
        let post = try #require(workspace.session.posts["p8"])
        let view = row(workspace, post: post, continuation: true)
        #expect(!view.showsSaved)
        view.openSaved()
        #expect(workspace.rightPane == nil)
        await workspace.session.setSaved(postId: post.id, saved: true)
        #expect(view.showsSaved)
        view.openSaved()
        view.openSaved()
        #expect(workspace.rightPane == .savedPosts)
        #expect(workspace.session.savedPostIds == [post.id])
        #expect(workspace.session.posts[post.id]?.isPinned == true)
        let rep = await MainSnapshot.render(view.background(Theme.content), size: CGSize(width: 380, height: 108))
        #expect(MainSnapshot.distinctColors(rep) > 4)
    }

    @Test func copyCodePreservesIndentationAndUnicodeWithoutLanguageOrFences() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let code = "if ready {\n    print(\"✅\")\n}"
        let block = CodeBlockView(language: "swift", code: code)
        block.copyCode(to: pasteboard)
        #expect(pasteboard.string(forType: .string) == code)
        CodeBlockView(language: nil, code: "  hello").copyCode(to: pasteboard)
        #expect(pasteboard.string(forType: .string) == "  hello")
    }
}
