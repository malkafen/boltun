import AppKit
import BoltunMarkup
import SwiftUI
import Testing
@testable import BoltunKit
@testable import BoltunUI

@MainActor @Suite(.serialized) struct ComposerPreviewTests {
    let channel = ComposerTarget(channelId: "town")
    let thread = ComposerTarget(channelId: "town", rootId: "p1")

    @Test func rendersTheOutgoingMessageLocallyWithoutSavingOrSending() async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let state = workspace.composer(for: channel)
        let other = workspace.composer(for: thread)
        let context = workspace.markupContext()
        let text = "  # 👋 @me ~town\n\n> **bold** :smile:\n\n|a|b|\n|-|-|\n|1|2|\n\n```swift\nlet n = 2\n```  "
        let upload = PendingUpload(filename: "file.txt", size: 4, state: .uploaded(FileInfo(id: "file", name: "file.txt")))
        state.replaceText(text, cursor: 6)
        state.uploads = [upload]
        let revision = state.textRevision
        other.replaceText("thread reply")
        state.showPreview(context: context)
        #expect(state.preview == MessageRenderer.render(state.trimmedText, context: context))
        #expect(!state.canSend)
        #expect(!state.canAttach)
        #expect(state.submit() == nil)
        #expect(state.perform(.send))
        await state.send()
        #expect(!other.isPreviewing)
        #expect(other.canSend)
        #expect(workspace.renderCache.renders == 0)
        state.userEdited(text: "unexpected", cursor: 0)
        state.userMovedCursor(0)
        state.requestFocus()
        #expect(state.canSend)
        #expect(state.text == text)
        #expect(state.textRevision == revision)
        #expect(state.cursor == 6)
        #expect(state.uploads == [upload])
        #expect(state.pendingSends == 0)
        #expect(transport.requests.isEmpty)
    }

    @Test func previewDoesNotRewriteDraftsOrPersistPrivateText() throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let storage = UserStorage(home: home)
        let server = ServerConfig(name: "Test", url: Fixture.serverURL)
        let workspace = Fixture.workspace()
        let session = workspace.session
        session.drafts = try TextDrafts(storage: storage, server: server) { Issue.record("Draft write failed") }
        session.config = ClientConfig(values: Fixture.licensedValues)
        session.license = ClientLicense(values: ["IsLicensed": "true", "SkuShortName": "entry"])
        let state = workspace.composer(for: channel)
        let file = storage.draftFile(serverId: server.id)
        state.replaceText(" original **draft**  ")
        session.drafts?.flush()
        let saved = try Data(contentsOf: file)
        state.beginEditing(try #require(session.posts["p4"]))
        state.replaceText("only editing")
        state.showPreview(context: workspace.markupContext())
        session.drafts?.flush()
        #expect(try Data(contentsOf: file) == saved)
        state.requestFocus()
        state.cancelEdit()
        #expect(state.text == " original **draft**  ")
        state.setBurnOnRead(true)
        state.replaceText("private text")
        state.showPreview(context: workspace.markupContext())
        #expect(state.burnOnRead)
        #expect(state.isPreviewing)
        session.drafts?.flush()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(workspace.renderCache.renders == 0)
    }

    @Test func editingAndEscapePreserveTheDraftAndDoNotSubmit() throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let state = workspace.composer(for: thread)
        let coordinator = ComposerTextView.Coordinator(state: state)
        let editor = ComposerNSTextView()
        state.replaceText("reply")
        state.beginEditing(try #require(workspace.session.posts["p4"]))
        state.replaceText("/literal")
        state.showPreview(context: workspace.markupContext())
        #expect(state.preview == [.paragraph(AttributedString("/literal"))])
        for key in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertTab(_:))] {
            #expect(coordinator.textView(editor, doCommandBy: key))
            #expect(state.isPreviewing)
        }
        #expect(state.submit() == nil)
        #expect(coordinator.textView(editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        #expect(!state.isPreviewing)
        #expect(state.editingPostId == "p4")
        #expect(state.text == "/literal")
        state.cancelEdit()
        #expect(state.text == "reply")
        #expect(transport.requests.isEmpty)
    }

    @Test func cancelsCompletionAndHandlesLiteralSlashes() async throws {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        let state = workspace.composer(for: thread)
        let context = workspace.markupContext()
        for text in ["", "  \n", "  /echo **hi**"] {
            state.replaceText(text)
            state.showPreview(context: context)
            #expect(!state.isPreviewing)
        }
        state.replaceText(" //echo hi")
        state.showPreview(context: context)
        #expect(state.preview == MessageRenderer.render("/echo hi", context: context))
        state.replaceText("hi @al")
        #expect(!state.isPreviewing)
        let suggestion = try #require(state.suggestions.first)
        state.showPreview(context: context)
        #expect(state.query == nil)
        #expect(!state.hasSuggestions)
        state.accept(suggestion)
        try await Task.sleep(for: .milliseconds(150))
        #expect(state.text == "hi @al")
        #expect(state.isPreviewing)
        #expect(transport.requests.isEmpty)
    }

    @Test func preservesNativeSelectionAndFocusAndSkipsRemoteImages() async throws {
        let workspace = Fixture.workspace()
        let state = workspace.composer(for: thread)
        let id = UUID().uuidString
        let fetch = ImageStore.shared.fetcher
        ImageStore.shared.fetcher = { url, client in
            if url.lastPathComponent == id {
                Issue.record("Preview fetched a remote image")
                throw APIError.invalidResponse
            }
            return try await fetch(url, client)
        }
        defer { ImageStore.shared.fetcher = fetch }
        let text = "👋 hello\n\n> ![private](https://example.com/\(id))"
        state.replaceText(text)
        let view = ComposerView(state: state, workspace: workspace, placeholder: "Reply")
        let hosting = NSHostingView(rootView: view.frame(width: 420, height: 300))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer {
            window.contentView = nil
            window.close()
        }
        func settle() async {
            for _ in 0..<6 {
                hosting.layoutSubtreeIfNeeded()
                MainSnapshot.pump(0.02)
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        await settle()
        let editor = try #require(findSubview(ComposerNSTextView.self, in: hosting))
        let range = NSRange(location: 3, length: 5)
        editor.setSelectedRange(range)
        state.requestFocus()
        state.showPreview(context: workspace.markupContext())
        await settle()
        #expect(!editor.isEditable)
        #expect(window.firstResponder !== editor)
        #expect(state.isPreviewing)
        func press(_ code: UInt16, _ key: String) throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code
            ))
            window.sendEvent(event)
        }
        try press(36, "\r")
        await settle()
        #expect(state.isPreviewing)
        #expect(state.pendingSends == 0)
        try press(53, "\u{1b}")
        await settle()
        #expect(!state.isPreviewing)
        #expect(editor.isEditable)
        #expect(editor.string == text)
        #expect(editor.selectedRange() == range)
        #expect(window.firstResponder === editor)
    }
}
