import AppKit
import Testing
@testable import BoltunKit
@testable import BoltunUI

@Suite @MainActor struct ConversationIsolationTests {
    @Test func imageCacheSeparatesAccountsAndTokenChanges() async {
        let store = ImageStore()
        let url = Fixture.serverURL.appending(path: "api/v4/files/image")
        var client = Fixture.session().client
        let allowed = client.cacheID
        store.fetcher = { _, client in
            guard client.cacheID == allowed else { throw APIError.invalidResponse }
            return (TestImages.png(seed: "image"), nil)
        }
        #expect(await store.image(for: url, client: Fixture.session().client, maxPixel: 32) == nil)
        #expect(await store.image(for: url, client: client, maxPixel: 32) != nil)
        #expect(store.cached(url, client: nil, maxPixel: 32) == nil)
        client.token = nil
        #expect(store.cached(url, client: client, maxPixel: 32) == nil)
        #expect(await store.image(for: url, client: client, maxPixel: 32) == nil)
    }

    @Test func quickLookChecksAccessAgainForAnotherSession() async throws {
        let first = Fixture.workspace()
        let second = Fixture.workspace()
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        first.previewDirectory = directory
        second.previewDirectory = directory
        let file = try #require(first.session.posts["p6"]?.metadata.files.last)
        let transport = try #require(first.session.client.transport as? RoutedTransport)
        transport.on("GET", "files/*", json: "private")
        #expect(await first.previewCopy(of: file) != nil)
        #expect(await second.previewCopy(of: file) == nil)
        #expect(await first.previewCopy(of: file) != nil)
        #expect(transport.requests("GET", "files/*").count == 1)
    }

    @Test func failedSendNeverGetsAppendedToAnEdit() async throws {
        let (workspace, gated, composer) = MainComposerQueueTests().make { _ in 500 }
        composer.replaceText("draft to retry")
        composer.submit()
        #expect(await eventually { gated.waitingCount == 1 })
        #expect(composer.lastOwnPost()?.id == "p4")
        composer.replaceText("new draft")
        workspace.beginEdit(try #require(workspace.session.posts["p4"]))
        composer.replaceText("edit")
        gated.releaseOne()
        #expect(await eventually { composer.pendingSends == 0 })
        #expect(composer.text == "edit")
        composer.cancelEdit()
        #expect(composer.text == "new draft\ndraft to retry")
    }

    @Test func burnOnReadCannotSilentlyBecomeAPermanentMessage() async {
        let workspace = Fixture.readInfoWorkspace()
        let composer = workspace.composer(for: ComposerTarget(channelId: "town"))
        composer.setBurnOnRead(true)
        composer.replaceText("draft")
        let pending = composer.submit()
        workspace.session.config = ClientConfig(values: ["MaxPostSize": "16383"])
        await pending?.value
        #expect(composer.text == "draft")
        #expect(composer.burnOnReadUnavailable)
        #expect(!composer.canSend)
        #expect(composer.submit() == nil)
        #expect((workspace.session.client.transport as? RoutedTransport)?.requests("POST", "posts").isEmpty == true)
        composer.setBurnOnRead(false)
        #expect(composer.canSend)
    }

    @Test func editingAndArchivedChannelsRejectUploads() throws {
        let workspace = Fixture.workspace()
        let composer = workspace.composer(for: ComposerTarget(channelId: "town"))
        workspace.beginEdit(try #require(workspace.session.posts["p4"]))
        let archived = workspace.composer(for: ComposerTarget(channelId: "old"))
        archived.replaceText("draft")
        #expect(!archived.canSend)
        for target in [composer, archived] {
            target.attach(data: Data([1]), filename: "example.png")
            #expect(target.uploads.isEmpty)
        }
        composer.cancelEdit()
        #expect(composer.canAttach)
    }

    @Test func switchingBackRestoresCursorAndImmediateInputFollowsCompletion() {
        let (state, coordinator, editor) = MainComposerViewTests().makeCoordinator()
        state.replaceText("🙂 @al xyz", cursor: 6)
        coordinator.applyText()
        #expect(editor.selectedRange().location == 6)
        #expect(coordinator.textView(editor, doCommandBy: #selector(NSResponder.insertTab(_:))))
        #expect(editor.string == "🙂 @alice  xyz")
        editor.insertText("x", replacementRange: editor.selectedRange())
        #expect(editor.string == "🙂 @alice x xyz")
    }

    func gatedWorkspace(_ gate: GatedTransport) -> Workspace {
        let session = ServerSession(serverId: UUID(), client: APIClient(baseURL: Fixture.serverURL, transport: gate))
        Fixture.populate(session)
        return Workspace(session: session, serverURL: Fixture.serverURL)
    }

    @Test func replacingThreadWithSearchClosesThreadAndIgnoresOlderResults() async throws {
        let routed = Fixture.transport()
        let path = "teams/t1/posts/search"
        let gate = GatedTransport(routed, method: "POST", path: path)
        let workspace = gatedWorkspace(gate)
        let first = try #require(workspace.session.posts["p1"])
        let second = try #require(workspace.session.posts["p2"])
        routed.on("GET", "posts/p1/thread", value: PostList(order: [first.id], posts: [first.id: first]))
        routed.on("POST", path, value: PostSearchResults(order: [first.id], posts: [first.id: first]))
        await workspace.openThread(rootId: first.id)
        workspace.searchQuery = "morning"
        let older = Task { await workspace.search() }
        #expect(await eventually { gate.waitingCount == 1 })
        #expect(workspace.session.threads[first.id] == nil)
        workspace.searchQuery = "checklist"
        let newer = Task { await workspace.search() }
        #expect(await eventually { gate.waitingCount == 2 })
        gate.releaseOne()
        await older.value
        #expect(workspace.isSearching)
        #expect(workspace.searchResults.isEmpty)
        routed.on("POST", path, value: PostSearchResults(order: [second.id], posts: [second.id: second]))
        gate.releaseOne()
        await newer.value
        workspace.searchQuery = "unsubmitted"
        #expect(workspace.searchedTerms == "checklist")
        #expect(workspace.searchResults.map(\.id) == [second.id])
        #expect(!workspace.isSearching)
    }

    @Test func slowThreadDoesNotTakeFocusBackOrScrollAnotherChannel() async throws {
        let routed = Fixture.transport()
        let path = "posts/p1/thread"
        let gate = GatedTransport(routed, method: "GET", path: path)
        let workspace = gatedWorkspace(gate)
        let root = try #require(workspace.session.posts["p1"])
        routed.on("GET", path, value: PostList(order: [root.id], posts: [root.id: root]))
        let reply = Task { await workspace.reply(to: root) }
        #expect(await eventually { gate.waitingCount == 1 })
        let thread = workspace.composer(for: ComposerTarget(channelId: "town", rootId: root.id))
        let revision = thread.focusRevision
        workspace.session.currentChannelId = "secret"
        workspace.focusComposer()
        gate.releaseOne()
        await reply.value
        #expect(thread.focusRevision == revision)
        #expect(revision == 1)
        await workspace.highlight(postId: root.id)
        #expect(workspace.scrollRequest == nil)
        #expect(workspace.highlightedPostId == nil)
    }
}
