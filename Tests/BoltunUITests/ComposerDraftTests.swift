import Foundation
import Testing
@testable import BoltunKit
@testable import BoltunUI

@MainActor @Suite struct ComposerDraftTests {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let server = ServerConfig(name: "Test", url: Fixture.serverURL)
    var storage: UserStorage { UserStorage(home: home) }
    var file: URL { storage.draftFile(serverId: server.id) }
    let target = ComposerTarget(channelId: "town")

    private func session(transport: RoutedTransport = Fixture.transport()) throws -> ServerSession {
        try storage.save(AppState(servers: [server]))
        let app = AppModel(store: storage, credentials: MemoryCredentialStore(), transport: transport)
        let session = app.makeSession(for: server)
        Fixture.populate(session)
        session.drafts?.debounce = .seconds(30)
        return session
    }

    @Test func quittingFlushesEachConversationAndRestoresCursor() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let first = try session()
        let targets = [target, ComposerTarget(channelId: "dm-alice"), ComposerTarget(channelId: "town", rootId: "p1")]
        for (index, target) in targets.enumerated() {
            let state = ComposerState(target: target, session: first)
            state.userEdited(text: "draft \(index) 👋", cursor: 0)
        }
        first.stop()
        let next = try session()
        for (index, target) in targets.enumerated() {
            let state = ComposerState(target: target, session: next)
            #expect(state.text == "draft \(index) 👋")
            #expect(state.cursor == state.text.utf16.count)
            #expect(state.uploads.isEmpty)
        }
        next.me = Fixture.alice
        #expect(ComposerState(target: target, session: next).text.isEmpty)
    }

    @Test func editsPreserveTheOriginalDraft() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let first = try session()
        let state = ComposerState(target: target, session: first)
        state.replaceText("regular")
        state.beginEditing(try #require(first.posts["p4"]))
        state.userEdited(text: "edit only", cursor: 0)
        first.stop()
        #expect(try ComposerState(target: target, session: session()).text == "regular")
    }

    @Test func excludesBurnOnReadCommandsAndCredentials() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let first = try session()
        first.config = ClientConfig(values: Fixture.licensedValues)
        first.license = ClientLicense(values: ["IsLicensed": "true", "SkuShortName": "entry"])
        let state = ComposerState(target: target, session: first)
        state.replaceText("regular")
        first.drafts?.flush()
        #expect(FileManager.default.fileExists(atPath: file.path))
        state.setBurnOnRead(true)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        state.replaceText("burn")
        first.drafts?.flush()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        state.replaceText("")
        state.setBurnOnRead(false)
        state.replaceText("/echo hello")
        first.drafts?.flush()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        state.replaceText("password=sample")
        first.stop()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func inFlightSendSurvivesShutdownAndDoesNotClearNewerText() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let (workspace, gate, composer) = MainComposerQueueTests().make()
        let session = workspace.session
        session.drafts = try TextDrafts(storage: storage, server: server) { Issue.record("Draft write failed") }
        composer.replaceText("pending")
        let send = try #require(composer.submit())
        #expect(await eventually { gate.waitingCount == 1 })
        session.drafts?.flush()
        let restored = try self.session()
        #expect(ComposerState(target: target, session: restored).text == "pending")
        composer.userEdited(text: "newer", cursor: 5)
        gate.releaseOne()
        await send.value
        session.stop()
        #expect(try ComposerState(target: target, session: self.session()).text == "newer")
    }

    @Test(arguments: [false, true])
    func failedSendsKeepBurnOnReadSeparateFromRegularDrafts(burnFirst: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let (workspace, gate, composer) = MainComposerQueueTests().make { _ in 500 }
        let session = workspace.session
        session.drafts = try TextDrafts(storage: storage, server: server) { Issue.record("Draft write failed") }
        session.config = ClientConfig(values: Fixture.licensedValues)
        session.license = ClientLicense(values: ["IsLicensed": "true", "SkuShortName": "entry"])
        composer.setBurnOnRead(burnFirst)
        composer.replaceText("first")
        let send = try #require(composer.submit())
        #expect(await eventually { gate.waitingCount == 1 })
        composer.setBurnOnRead(!burnFirst)
        composer.replaceText("second")
        gate.releaseOne()
        await send.value
        #expect(composer.hasDeferredPost)
        #expect(composer.text == "second")
        #expect(composer.burnOnRead == !burnFirst)
        #expect(session.draft(channelId: "town", rootId: "") == (burnFirst ? "second" : ""))
        session.drafts?.flush()
        #expect(FileManager.default.fileExists(atPath: file.path) == burnFirst)
        composer.replaceText("")
        composer.setBurnOnRead(false)
        composer.restoreDeferredPost()
        #expect(composer.text == "first")
        #expect(composer.burnOnRead == burnFirst)
        session.drafts?.flush()
        #expect(FileManager.default.fileExists(atPath: file.path) == !burnFirst)
        #expect(session.draft(channelId: "town", rootId: "") == (burnFirst ? "" : "first"))
        let retry = try #require(composer.submit())
        #expect(await eventually { gate.waitingCount == 1 })
        gate.releaseOne()
        await retry.value
        let request = try #require(gate.inner.requests("POST", "posts").last)
        #expect(body(request)["type"] as? String == (burnFirst ? "burn_on_read" : ""))
        #expect(body(request)["message"] as? String == "first")
    }

    @Test func successfulSendRemovesDraftAndFailureRestoresIt() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let transport = Fixture.transport()
        let first = try session(transport: transport)
        let state = ComposerState(target: target, session: first)
        state.replaceText("retry")
        await state.send()
        first.stop()
        let next = try session(transport: transport)
        let restored = ComposerState(target: target, session: next)
        #expect(restored.text == "retry")
        transport.on("POST", "posts", value: Post(id: "result", userId: "me", channelId: "town", message: "retry"))
        await restored.send()
        next.stop()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}
