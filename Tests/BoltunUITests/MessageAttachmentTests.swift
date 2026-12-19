import SwiftUI
import Testing
@testable import BoltunKit
@testable import BoltunUI

@MainActor
struct MessageAttachmentTests {
    @Test func concealedFilesStayHiddenAndDisappearingFilesSkipQuickLook() async {
        let transport = Fixture.transport()
        let workspace = Fixture.workspace(transport: transport)
        var post = Fixture.townPosts()[6]
        post.type = PostType.burnOnRead
        let context = workspace.timelineContext(lastViewedAt: 0, showReplyContext: true)
        let model = TimelineBuilder.row(for: post, previous: nil, continuation: false, context: context)
        #expect(!MessageRow(model: model, workspace: workspace).showsAttachments)
        await FileChip(file: post.metadata.files[1], workspace: workspace, allowsQuickLook: false).preview()
        #expect(transport.requests.isEmpty)
    }

    @Test func fileChipPreviewsWithoutSavingADownload() async throws {
        let (workspace, directory) = ChannelFilesWorkspaceTests.workspace()
        defer { try? FileManager.default.removeItem(at: directory) }
        var previews: [URL] = []
        workspace.quickLook = { previews.append($0) }
        for file in ChannelFilesWorkspaceTests.files where file.kind == .pdf || file.kind == .svg {
            await FileChip(file: file, workspace: workspace).preview()
            #expect(previews.last?.lastPathComponent == file.name)
            #expect(workspace.previewFile == nil)
        }
        #expect(previews.count == 2)
        #expect(!FileManager.default.fileExists(atPath: workspace.downloadDirectory.path))
    }

    @Test func uploadedImageUsesDraftGalleryAndDoesNotRemoveTheFile() async {
        let (workspace, _) = ChannelFilesWorkspaceTests.workspace()
        let first = ChannelFilesWorkspaceTests.files[1]
        let second = FileInfo(id: "other", name: "other.jpg", extension: "jpg")
        let upload = PendingUpload(filename: first.name, size: first.size, state: .uploaded(first))
        var selected: FileInfo?
        let chip = UploadChip(upload: upload, onPreview: { selected = $0 }) {
            Issue.record("Preview must not remove the attachment")
        }
        chip.onPreview(first)
        #expect(selected == first)
        #expect(await workspace.previewChannelFile(first, gallery: [first, ChannelFilesWorkspaceTests.files[0], second]) == .sheet)
        #expect(workspace.previewGallery == [first, second])
        #expect(workspace.previewFile == first)
    }

    @Test func integrationLinksAllowOnlyWebDestinationsAndKeepPlainText() async throws {
        let value = JSONValue.object([
            "author_name": .string("Team"), "author_link": .string("https://example.com/team"),
            "title": .string("Release"), "title_link": .string("https://example.com/release"),
            "text": .string("[Docs](https://example.com/docs)\n\n[App](boltun://other/path)"),
        ])
        let card = AttachmentSummary(value)
        #expect(card.author == "Team")
        #expect(card.authorURL?.absoluteString == "https://example.com/team")
        #expect(card.titleURL?.absoluteString == "https://example.com/release")
        let text = AttachmentSummary.linkedText(card.text)
        #expect(text.runs.compactMap { $0.link?.absoluteString } == ["https://example.com/docs"])
        #expect(String(text.characters) == "Docs\n\nApp")
        #expect(AttachmentSummary.linkedText("Raw *text*") == AttributedString("Raw *text*"))
        #expect(AttachmentSummary.linkedText("https://example.com/path").runs.first?.link?.host() == "example.com")
        let rep = await MainSnapshot.render(AttachmentsView(attachments: [value]), size: CGSize(width: 320, height: 180))
        #expect(MainSnapshot.distinctColors(rep) > 4)
    }

    @Test func markdownImagesRespectPreviewPrivacyAndRejectNonWebSources() throws {
        let url = try #require(URL(string: "https://example.com/image.png"))
        #expect(MarkdownImage(url: url, alt: "", client: nil, enabled: true).source == url)
        #expect(MarkdownImage(url: url, alt: "", client: nil, enabled: false).source == nil)
        for raw in ["file:///tmp/sample", "javascript:alert(1)", "https://", "/relative", "https://user@example.com/photo", "boltun://debug/path"] {
            #expect(AttachmentSummary.webURL(raw) == nil)
            if let url = URL(string: raw) {
                #expect(MarkdownImage(url: url, alt: "", client: nil, enabled: true).source == nil)
            }
        }
    }
}
