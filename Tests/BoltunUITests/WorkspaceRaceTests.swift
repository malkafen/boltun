import Foundation
import Testing
@testable import BoltunKit
@testable import BoltunUI

@Suite @MainActor struct WorkspaceRaceTests {
    @Test func latestJumpWinsWhileBothTargetsNeedTheSamePage() async throws {
        let path = "channels/town/posts"
        let gate = GatedTransport(Fixture.transport(), method: "GET", path: path)
        let workspace = ConversationIsolationTests().gatedWorkspace(gate)
        let session = workspace.session
        let first = try #require(session.posts["p1"])
        let second = try #require(session.posts["p2"])
        session.timelines["town"]?.postIds = ["p4"]
        session.timelines["town"]?.hasMoreOlder = true
        gate.inner.on("GET", path, value: PostList(order: ["p2", "p1"], posts: ["p1": first, "p2": second]))

        let older = Task { await workspace.jump(to: first) }
        #expect(await eventually { gate.waitingCount == 1 })
        let sequence = workspace.scrollSequence
        let newer = Task { await workspace.jump(to: second) }
        #expect(await eventually(timeout: .seconds(60)) { workspace.scrollSequence > sequence })
        gate.releaseOne()
        await older.value
        await newer.value

        #expect(workspace.highlightedPostId == second.id)
        #expect(workspace.scrollRequest?.target == .post(second.id))
        #expect(gate.inner.requests("GET", path).count == 1)
    }

    @Test(arguments: [false, true])
    func olderResultsOpenInTheirThread(saved: Bool) async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let session = workspace.session
        let post = try #require(session.posts["p1"])
        session.timelines["town"]?.postIds.removeAll { $0 == post.id }
        session.timelines["town"]?.hasMoreOlder = false
        let history = session.timelines["town"]
        let thread = PostList(order: [post.id], posts: [post.id: post])
        transport.on("GET", "posts/p1/thread", value: thread)
        workspace.rightPane = saved ? .savedPosts : .search
        await workspace.jump(to: post)
        #expect(workspace.threadRootId == post.id)
        #expect(workspace.highlightedPostId == post.id)
        #expect(workspace.scrollRequest == nil)
        #expect(session.timelines["town"] == history)
    }

    @Test(arguments: [false, true])
    func replacingResultsWhileChangingChannelsCancelsJump(newSearch: Bool) async throws {
        let gate = GatedTransport(Fixture.transport(), method: "GET", path: "channels/town/posts")
        let workspace = ConversationIsolationTests().gatedWorkspace(gate)
        workspace.session.currentChannelId = "secret"
        let post = try #require(workspace.session.posts["p1"])
        workspace.rightPane = newSearch ? .search : .savedPosts
        let jump = Task { await workspace.jump(to: post) }
        #expect(await eventually { gate.waitingCount == 1 })
        if newSearch {
            workspace.searchQuery = "latest"
            await workspace.search()
        } else {
            workspace.closeRightPane()
        }
        gate.releaseOne()
        await jump.value
        #expect(workspace.rightPane == (newSearch ? .search : nil))
        #expect(workspace.highlightedPostId == nil)
        #expect(workspace.scrollRequest == nil)
    }

    @Test func manualScrollSupersedesPendingJump() async throws {
        let path = "channels/town/posts"
        let gate = GatedTransport(Fixture.transport(), method: "GET", path: path)
        let workspace = ConversationIsolationTests().gatedWorkspace(gate)
        let session = workspace.session
        session.currentChannelId = "secret"
        let post = try #require(session.posts["p1"])
        gate.inner.on("GET", path, value: PostList(order: [], posts: [:]))

        let jump = Task { await workspace.jump(to: post) }
        #expect(await eventually { gate.waitingCount == 1 })
        workspace.requestScroll(.bottom)
        gate.releaseOne()
        await jump.value

        #expect(workspace.scrollRequest?.target == .bottom)
        #expect(workspace.highlightedPostId == nil)
    }

    @Test(arguments: [false, true])
    func delayedQuickLookDoesNotOpenAfterChangingWorkspaceOrToken(changeToken: Bool) async {
        let gate = GatedTransport(ChannelFilesWorkspaceTests.transport(), method: "GET", path: "files/f-doc")
        let workspace = ConversationIsolationTests().gatedWorkspace(gate)
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        workspace.previewDirectory = directory
        var opened: [URL] = []
        workspace.quickLook = { opened.append($0) }
        let file = ChannelFilesWorkspaceTests.files[0]
        let preview = Task { await workspace.previewChannelFile(file) }
        #expect(await eventually { gate.waitingCount == 1 })
        if changeToken {
            workspace.session.updateToken("replacement")
        } else {
            workspace.closeQuickLook()
            workspace.quickLookOwner = UUID()
        }
        let retry = Task { await workspace.previewChannelFile(file) }
        #expect(await eventually { gate.waitingCount == 2 })
        gate.releaseOne()
        #expect(await preview.value == nil)
        #expect(opened.isEmpty)
        #expect(workspace.preparingPreviews.contains(file.id))
        gate.releaseOne()
        #expect(await retry.value != nil)
        #expect(opened.count == 1)
        #expect(workspace.preparingPreviews.isEmpty)
    }
}
