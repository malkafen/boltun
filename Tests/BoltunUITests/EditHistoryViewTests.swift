import AppKit
import Testing
@testable import BoltunKit
@testable import BoltunUI

@MainActor @Suite struct EditHistoryViewTests {
    @Test func historyRendersWithFileNamesAndDoesNotFetchEmbeddedImages() async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let session = workspace.session
        let current = try #require(session.posts["p4"])
        let path = "posts/p4/edit_history"
        let original = #"""
        [{"id":"prior","original_id":"p4","channel_id":"town","user_id":"me","create_at":100,"delete_at":200,
          "message":"![image](https://example.com/previous.png)","metadata":{"files":[{"id":"f1","name":"example.txt"}]}}]
        """#
        transport.on("GET", path, json: original)
        let target = EditHistoryTarget(id: current.id, account: session.client.cacheID)
        let sheet = EditHistorySheet(workspace: workspace, target: target)
        let image = await MainSnapshot.render(sheet, size: CGSize(width: 510, height: 410))
        #expect(MainSnapshot.distinctColors(image, samples: 68) > 5)
        #expect(transport.requests("GET", path).count == 1)
        #expect(transport.requests.count == 1)
        #expect(session.posts["prior"] == nil)
        session.updateToken(nil)
        await MainSnapshot.render(sheet, size: CGSize(width: 510, height: 410))
        #expect(transport.requests.count == 1)
    }

    @Test(arguments: [403, 404, 503])
    func restrictedAndFailedRequestsDoNotLoop(status: Int) async {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let path = "posts/p4/edit_history"
        transport.on("GET", path, status: status, json: "{}")
        let target = EditHistoryTarget(id: "p4", account: workspace.session.client.cacheID)
        let sheet = EditHistorySheet(workspace: workspace, target: target)
        await MainSnapshot.render(sheet, size: CGSize(width: 510, height: 410))
        #expect(transport.requests("GET", path).count == 1)
        #expect(workspace.visibleError == nil)
    }

    @Test func onlyTheCurrentVersionStartsExpandedAndOnlyChangedTextCanBeUsed() throws {
        let workspace = Fixture.workspace()
        var post = try #require(workspace.session.posts["p4"])
        let target = EditHistoryTarget(id: post.id, account: workspace.session.client.cacheID)
        let editAt = post.editAt
        func row(_ version: Post) -> EditHistoryRow {
            EditHistoryRow(workspace: workspace, target: target, editAt: editAt, version: MessageVersion(version))
        }
        #expect(row(post).title == "Current")
        #expect(row(post).expanded)
        #expect(!row(post).offersEdit)
        post.id = "prior"
        #expect(row(post).title == "Edited")
        #expect(!row(post).expanded)
        #expect(!row(post).offersEdit)
        post.editAt = 0
        post.message = "Older text"
        #expect(row(post).title == "Original")
        #expect(row(post).offersEdit)
        post.message = "  "
        #expect(!row(post).offersEdit)
    }

    @Test func copyingAndPreparingAnEditWaitForExplicitSaveAndKeepDrafts() async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let post = try #require(workspace.session.posts["p4"])
        let target = EditHistoryTarget(id: post.id, account: workspace.session.client.cacheID)
        let state = workspace.composer(for: ComposerTarget(channelId: post.channelId))
        state.replaceText("Private draft")
        let version = MessageVersion(Post(id: "prior", userId: "me", channelId: "town", message: "**Previous** text"))
        target.copyText(version, editAt: post.editAt, in: workspace)
        #expect(workspace.pasteboard.string(forType: .string) == version.message)
        #expect(state.text == "Private draft")
        #expect(target.useText(version, editAt: post.editAt, in: workspace))
        #expect(state.editingPostId == post.id)
        #expect(state.text == version.message)
        #expect(workspace.session.posts[post.id]?.message == post.message)
        state.cancelEdit()
        #expect(state.text == "Private draft")
        #expect(target.useText(version, editAt: post.editAt, in: workspace))
        #expect(transport.requests.isEmpty)
        let path = "posts/p4/patch"
        var updated = post
        updated.message = "Reviewed text"
        transport.on("PUT", path, value: updated)
        state.replaceText(updated.message)
        await state.send()
        #expect(transport.requests("PUT", path).count == 1)
        #expect(state.editingPostId == nil)
        #expect(state.text == "Private draft")
        #expect(workspace.session.posts[post.id]?.message == updated.message)
    }

    @Test func threadRestorationCannotReplaceAnExistingEditOrWriteToTheChannel() throws {
        let workspace = Fixture.workspace()
        let post = try #require(workspace.session.posts["p4"])
        let target = EditHistoryTarget(id: post.id, account: workspace.session.client.cacheID, inThread: true)
        let version = MessageVersion(Post(id: "prior", userId: "me", channelId: "town", message: "/echo sample"))
        let channel = workspace.composer(for: ComposerTarget(channelId: post.channelId))
        let thread = workspace.composer(for: ComposerTarget(channelId: post.channelId, rootId: post.id))
        channel.replaceText("Channel draft")
        thread.replaceText("Thread draft")
        #expect(!target.useText(version, editAt: post.editAt, in: workspace))
        workspace.rightPane = .thread(post.id)
        channel.beginEditing(post)
        channel.replaceText("Channel edit")
        #expect(!target.useText(version, editAt: post.editAt, in: workspace))
        #expect(channel.text == "Channel edit")
        #expect(thread.editingPostId == nil)
        channel.cancelEdit()
        #expect(target.useText(version, editAt: post.editAt, in: workspace))
        #expect(!thread.isSlashCommand)
        #expect(thread.editingPostId == post.id)
        thread.replaceText("Unfinished edit")
        #expect(!target.useText(version, editAt: post.editAt, in: workspace))
        #expect(thread.text == "Unfinished edit")
        thread.cancelEdit()
        #expect(thread.text == "Thread draft")
        #expect(channel.text == "Channel draft")
        #expect(channel.editingPostId == nil)
    }

    @Test func rejectsStaleHistoryAndIneligibleEditors() throws {
        let workspace = Fixture.workspace()
        let session = workspace.session
        let post = try #require(session.posts["p4"])
        let target = EditHistoryTarget(id: post.id, account: session.client.cacheID)
        let version = MessageVersion(Post(id: "prior", userId: "me", channelId: "town", message: "Older text"))
        let state = workspace.composer(for: ComposerTarget(channelId: "town"))
        state.replaceText("Draft")
        #expect(!target.useText(version, editAt: post.editAt + 1, in: workspace))
        session.currentChannelId = "secret"
        #expect(!target.useText(version, editAt: post.editAt, in: workspace))
        session.currentChannelId = "town"
        session.channels["town"]?.deleteAt = 1
        #expect(!target.useText(version, editAt: post.editAt, in: workspace))
        session.channels["town"]?.deleteAt = 0
        state.showPreview(context: workspace.markupContext())
        #expect(!target.useText(version, editAt: post.editAt, in: workspace))
        state.requestFocus()
        session.updateToken(nil)
        #expect(!target.useText(version, editAt: post.editAt, in: workspace))
        workspace.pasteboard.clearContents()
        target.copyText(version, editAt: post.editAt, in: workspace)
        #expect(workspace.pasteboard.string(forType: .string) == nil)
        #expect(state.editingPostId == nil)
        #expect(state.text == "Draft")
    }
}
