import SwiftUI
import Testing
@testable import BoltunKit
@testable import BoltunUI

@MainActor
@Suite struct SavedPostsUITests {
    let path = "users/me/posts/flagged"

    @Test func pagesRetryDeduplicationAndRemoval() async throws {
        let transport = Fixture.transport()
        let session = Fixture.session(transport: transport)
        let model = SavedPostsModel(pageSize: 2)
        await model.reload(in: session)
        #expect(!model.hasMore(in: session))
        #expect(transport.requests("GET", path).isEmpty)
        for id in ["p1", "p2", "p3", "p4"] {
            await session.setSaved(postId: id, saved: true)
        }
        transport.on("GET", path, value: PostList(order: ["p4", "p3"], posts: session.posts))
        await model.reload(in: session)
        #expect(model.ids == ["p4", "p3"])
        #expect(model.hasMore(in: session))
        transport.on("GET", path, status: 500, json: #"{"message":"Unavailable"}"#)
        await model.loadMore(in: session)
        #expect(model.failed)
        #expect(model.nextPage == 1)
        #expect(model.ids == ["p4", "p3"])
        transport.on("GET", path, value: PostList(order: ["p3", "p2"], posts: session.posts))
        await model.loadMore(in: session)
        #expect(!model.failed)
        #expect(model.ids == ["p4", "p3", "p2"])
        #expect(!model.hasMore(in: session))
        session.posts["p3"]?.message = "edited"
        session.removePost("p4")
        transport.on("POST", "users/me/preferences/delete", json: "{}")
        await session.setSaved(postId: "p2", saved: false)
        let visible = model.posts(in: session)
        #expect(visible.map(\.id) == ["p3"])
        #expect(visible.first?.message == "edited")
    }

    @Test func aFilteredPageDoesNotHideLaterPages() async {
        let transport = Fixture.transport()
        let session = Fixture.session(transport: transport)
        let model = SavedPostsModel(pageSize: 2)
        for id in ["p1", "p2", "p3"] {
            await session.setSaved(postId: id, saved: true)
        }
        session.removePost("p3")
        transport.on("GET", path, value: PostList(order: ["p2"], posts: session.posts))
        await model.reload(in: session)
        #expect(model.ids == ["p2"])
        #expect(model.hasMore(in: session))
        transport.on("GET", path, value: PostList(order: ["p1"], posts: session.posts))
        await model.loadMore(in: session)
        #expect(model.ids == ["p2", "p1"])
        #expect(!model.hasMore(in: session))
    }

    @Test func opensFromThreadRendersAndJumpsToSavedReply() async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let session = workspace.session
        let reply = try #require(session.posts["p3"])
        session.collapsedThreads = true
        session.posts["p6"]?.message = ""
        let result = PostList(order: ["p6", "p3", "p1"], posts: session.posts)
        transport.on("GET", "posts/p1/thread", value: result)
        transport.on("GET", path, value: result)
        await session.setSaved(postId: reply.id, saved: true)
        await session.setSaved(postId: "p6", saved: true)
        await workspace.openThread(rootId: "p1")
        workspace.toggleSavedPosts()
        #expect(workspace.rightPane == .savedPosts)
        #expect(session.threads["p1"] == nil)
        let pane = await MainSnapshot.render(RightPaneView(workspace: workspace), size: CGSize(width: 380, height: 380))
        #expect(MainSnapshot.distinctColors(pane) > 3)
        #expect(!transport.requests("GET", path).isEmpty)
        await workspace.jump(to: reply)
        #expect(workspace.rightPane == .thread("p1"))
        #expect(workspace.highlightedPostId == "p3")
        workspace.toggleSavedPosts()
        workspace.toggleSavedPosts()
        #expect(workspace.rightPane == nil)
    }

    @Test func automationSavesTogglesAndUnsaves() async throws {
        let harness = await Harness.connected()
        let (automation, _, _, _) = AppDebugAutomationTests().make(harness)
        let workspace = try automation.currentWorkspace()
        harness.transport.set("PUT users/me/preferences", "{}")
        harness.transport.set("POST users/me/preferences/delete", "{}")
        let id = try await automation.runCommand("save-post", number: 1, workspace: workspace)
        #expect(id == "p1")
        #expect(workspace.session.savedPostIds == [id])
        _ = try await automation.runCommand("saved-posts", number: nil, workspace: workspace)
        #expect(automation.uiState()?.rightPane == "saved-posts")
        _ = try await automation.runCommand("unsave-post", number: 1, workspace: workspace)
        #expect(workspace.session.savedPostIds.isEmpty)
    }
}
