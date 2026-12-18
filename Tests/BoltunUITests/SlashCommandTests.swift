import Foundation
import Testing
@testable import BoltunKit
@testable import BoltunUI

@Suite @MainActor struct SlashCommandTests {
    @Test func channelThreadAndDirectCommandsPreserveTheirContext() async throws {
        let transport = Fixture.transport()
        transport.on("POST", "commands/execute", json: #"{"response_type":"in_channel","text":"published","goto_location":"https://example.com"}"#)
        let workspace = Fixture.workspace(transport: transport)
        workspace.openExternal = { _ in Issue.record("Unexpected navigation") }
        for target in [ComposerTarget(channelId: "town"), ComposerTarget(channelId: "town", rootId: "p1"),
                       ComposerTarget(channelId: "dm-alice"), ComposerTarget(channelId: "gm")] {
            let composer = workspace.composer(for: target)
            composer.replaceText("/echo hello 👋")
            await composer.send()
            #expect(composer.text.isEmpty)
            #expect(composer.ephemeralReply == nil)
            let request = try #require(transport.requests("POST", "commands/execute").last)
            #expect(body(request) as? [String: String] == [
                "command": "/echo hello 👋", "channel_id": target.channelId, "team_id": "t1", "root_id": target.rootId,
            ])
        }
        #expect(transport.requests("POST", "commands/execute").count == 4)
        #expect(transport.requests("POST", "posts").isEmpty)
        #expect(workspace.session.pendingPostIds.isEmpty)
        #expect(!workspace.session.posts.values.contains { $0.message == "published" })
    }

    @Test func invalidCommandStaysPrivateAndEditable() async {
        let transport = Fixture.transport()
        transport.on("POST", "commands/execute", status: 404, json: #"{"id":"bad_command","message":"Unknown command"}"#)
        let workspace = Fixture.workspace(transport: transport)
        let composer = workspace.composer(for: ComposerTarget(channelId: "town"))
        composer.replaceText(" /invalid private ")
        await composer.send()
        #expect(workspace.visibleError == "Unknown command")
        #expect(composer.text == " /invalid private ")
        #expect(composer.canSend)
        #expect(transport.requests("POST", "posts").isEmpty)
        #expect(!workspace.session.posts.values.contains { $0.message.contains("private") })
        transport.on("POST", "commands/execute", json: "{}")
        await composer.send()
        #expect(workspace.visibleError == nil)
        #expect(composer.text.isEmpty)
    }

    @Test func escapedCommandsAndEditsStayLiteral() async throws {
        let transport = Fixture.transport()
        let post = Post(id: "p4", userId: "me", channelId: "town", message: "/help")
        transport.on("POST", "posts", value: post)
        transport.on("PUT", "posts/p4/patch", value: post)
        let workspace = Fixture.workspace(transport: transport)
        let composer = workspace.composer(for: ComposerTarget(channelId: "town"))
        composer.replaceText("//help")
        await composer.send()
        composer.beginEditing(post)
        composer.replaceText("/help")
        await composer.send()
        let sent = try #require(transport.requests("POST", "posts").first)
        #expect(body(sent)["message"] as? String == "/help")
        #expect(transport.requests("PUT", "posts/p4/patch").count == 1)
        #expect(transport.requests("POST", "commands/execute").isEmpty)
    }

    @Test func attachmentsAndUnsafeLeaveDoNotRunOrPost() {
        let workspace = Fixture.workspace()
        let composer = workspace.composer(for: ComposerTarget(channelId: "town"))
        composer.replaceText("/")
        #expect(!composer.canSend)
        composer.replaceText("/echo test")
        composer.uploads = [PendingUpload(filename: "sample", size: 5, state: .uploaded(FileInfo(id: "f1", name: "sample")))]
        #expect(composer.commandWarning != nil)
        #expect(composer.submit() == nil)
        #expect(composer.uploadedFileIds == ["f1"])
        for target in [ComposerTarget(channelId: "town", rootId: "p1"), ComposerTarget(channelId: "secret")] {
            let state = workspace.composer(for: target)
            state.replaceText("/LEAVE")
            #expect(state.commandWarning != nil)
            #expect(!state.canSend)
        }
    }

    @Test func inFlightCommandCannotBeRepeatedOrOverwriteNewText() async throws {
        let transport = Fixture.transport()
        transport.on("POST", "commands/execute", json: #"{"response_type":"ephemeral","text":"done"}"#)
        let gate = GatedTransport(transport, method: "POST", path: "commands/execute")
        let session = ServerSession(serverId: UUID(), client: APIClient(baseURL: Fixture.serverURL, transport: gate))
        Fixture.populate(session)
        let state = ComposerState(target: ComposerTarget(channelId: "dm-alice"), session: session)
        state.replaceText("/run")
        let task = try #require(state.submit())
        session.currentTeamId = "t2"
        #expect(await eventually { gate.waitingCount == 1 })
        #expect(state.submit() == nil)
        #expect(state.pendingSends == 1)
        state.replaceText("new text")
        gate.releaseOne()
        await task.value
        #expect(state.text == "new text")
        #expect(state.canSend)
        let request = try #require(transport.requests("POST", "commands/execute").first)
        #expect(body(request)["team_id"] as? String == "t1")
        #expect(state.ephemeralReply?.message == "done")
    }

    @Test func editingDuringExecutionDoesNotResurrectTheCommand() async throws {
        let transport = Fixture.transport()
        transport.on("POST", "commands/execute", json: "{}")
        let gate = GatedTransport(transport, method: "POST", path: "commands/execute")
        let session = ServerSession(serverId: UUID(), client: APIClient(baseURL: Fixture.serverURL, transport: gate))
        Fixture.populate(session)
        let state = ComposerState(target: ComposerTarget(channelId: "town"), session: session)
        state.replaceText("/run")
        let task = try #require(state.submit())
        #expect(await eventually { gate.waitingCount == 1 })
        let post = try #require(session.posts["p4"])
        state.beginEditing(post)
        gate.releaseOne()
        await task.value
        #expect(state.text == post.message)
        state.cancelEdit()
        #expect(state.text.isEmpty)
        #expect(!state.canSend)
    }

    @Test func failedPostNeverBecomesCommandArguments() async throws {
        let (workspace, gate, state) = MainComposerQueueTests().make { _ in 500 }
        gate.inner.on("POST", "commands/execute", json: "{}")
        state.replaceText("private message")
        let task = try #require(state.submit())
        #expect(await eventually { gate.waitingCount == 1 })
        state.replaceText("/echo command")
        gate.releaseOne()
        await task.value
        #expect(state.hasDeferredPost)
        state.restoreDeferredPost()
        #expect(state.text == "/echo command")
        await state.send()
        let request = try #require(gate.inner.requests("POST", "commands/execute").first)
        #expect(body(request)["command"] as? String == "/echo command")
        #expect(workspace.visibleError == nil)
        state.restoreDeferredPost()
        #expect(state.text == "private message")
        #expect(!state.hasDeferredPost)
    }

    @Test func privateFallbackAppearsOnlyInItsComposer() async throws {
        let transport = Fixture.transport()
        transport.on("POST", "commands/execute", json: #"{"text":"**private**","attachments":[{"text":"details"}],"extra_responses":[{"response_type":"ephemeral","text":"second"}]}"#)
        let workspace = Fixture.workspace(transport: transport)
        let state = workspace.composer(for: ComposerTarget(channelId: "town", rootId: "p1"))
        state.replaceText("/help")
        await state.send()
        #expect(workspace.composer(for: ComposerTarget(channelId: "town")).ephemeralReply == nil)
        #expect(workspace.composer(for: ComposerTarget(channelId: "offtopic", rootId: "p1")).ephemeralReply == nil)
        let last = try #require(state.ephemeralReply)
        #expect(last.message == "second")
        workspace.session.dismissEphemeral(id: last.id)
        #expect(state.ephemeralReply?.message == "**private**")
        #expect(state.ephemeralReply?.attachments.count == 1)
        let image = await MainSnapshot.render(ComposerView(state: state, workspace: workspace, placeholder: "Reply"), size: CGSize(width: 540, height: 280))
        #expect(MainSnapshot.distinctColors(image) > 2)
        workspace.session.stop()
        #expect(state.ephemeralReply == nil)
    }
}
