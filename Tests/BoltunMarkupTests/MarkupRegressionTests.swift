import Foundation
import Testing
@testable import BoltunMarkup

@Suite struct MarkupRegressionTests {
    @Test func hostileLinkSchemesNeverBecomeClickable() {
        for scheme in ["javascript", "vbscript", "data", "file"] {
            let rendered = paragraph("[open](\(scheme):alert(1))")
            #expect(links(in: rendered).isEmpty, "unexpected clickable \(scheme) URL")
        }
    }

    @Test func standaloneImagesKeepAltTextAndResolveRelativeURLs() {
        let context = MarkupContext(serverURL: URL(string: "https://chat.example.com/team/"))
        let blocks = MessageRenderer.render("![diagram](img.png)", context: context)
        #expect(blocks == [.image(url: URL(string: "https://chat.example.com/team/img.png")!, alt: "diagram")])
    }

    @Test func convertsHugeLinkedAndNestedInputWithoutLosingTail() {
        let message = String(repeating: "[x](https://example.com) **bold** ", count: 12_000) + "tail"
        let blocks = MessageRenderer.render(message)
        let plain = MessageRenderer.plainText(of: blocks)
        #expect(plain.hasSuffix("tail"))
        #expect(plain.contains("bold"))
    }
}
