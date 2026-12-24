import Foundation
import Testing
@testable import BoltunUI

@Suite struct ComposerFormatTests {
    struct Marked: Equatable, CustomStringConvertible {
        var text: String
        var selection: NSRange

        init(text: String, selection: NSRange) {
            self.text = text
            self.selection = selection
        }

        init(_ marked: String) {
            let parts = marked.components(separatedBy: "|")
            let start = parts[0].utf16.count
            text = parts.joined()
            selection = NSRange(location: start, length: parts.count > 2 ? parts[1].utf16.count : 0)
        }

        var description: String {
            let source = NSMutableString(string: text)
            if selection.length > 0 { source.insert("|", at: NSMaxRange(selection)) }
            source.insert("|", at: selection.location)
            return source as String
        }
    }

    func apply(_ format: ComposerFormat, _ marked: String) -> String {
        let input = Marked(marked)
        let edit = ComposerFormatter.edit(format, text: input.text, selection: input.selection)
        let text = (input.text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        return Marked(text: text, selection: edit.selection).description
    }

    @Test(arguments: [
        (ComposerFormat.bold, "say |hello| now", "say **|hello|** now"),
        (.italic, "say |hello| now", "say *|hello|* now"),
        (.strikethrough, "say |hello| now", "say ~~|hello|~~ now"),
        (.code, "say |hello| now", "say `|hello|` now"),
        (.bold, "👋 |привет|", "👋 **|привет|**"),
    ])
    func wrapsAndUnwrapsTheSelection(format: ComposerFormat, plain: String, formatted: String) {
        #expect(apply(format, plain) == formatted)
        #expect(apply(format, formatted) == plain)
    }

    @Test func insertsMarkersAroundTheCaretAndRemovesThemAgain() {
        #expect(apply(.bold, "a |") == "a **|**")
        #expect(apply(.bold, "a **|**") == "a |")
        #expect(apply(.italic, "|") == "*|*")
        #expect(apply(.code, "|") == "`|`")
    }

    @Test func removesMarkersInsideTheSelection() {
        #expect(apply(.bold, "|**hello**|") == "|hello|")
        #expect(apply(.italic, "|*hello*|") == "|hello|")
        #expect(apply(.code, "|`hello`|") == "|hello|")
        #expect(apply(.bold, "|****|") == "**|****|**")
    }

    @Test func combinesBoldAndItalic() {
        #expect(apply(.italic, "**|hello|**") == "***|hello|***")
        #expect(apply(.bold, "*|hello|*") == "***|hello|***")
        #expect(apply(.italic, "***|hello|***") == "**|hello|**")
        #expect(apply(.bold, "***|hello|***") == "*|hello|*")
        #expect(apply(.italic, "|**hello**|") == "*|**hello**|*")
    }

    @Test func keepsSurroundingWhitespaceOutsideTheMarkers() {
        #expect(apply(.bold, "say| hello |now") == "say **|hello|** now")
        #expect(apply(.bold, "a|  |b") == "a**|**  b")
    }

    @Test func fencesMultilineCode() {
        #expect(apply(.code, "|let a = 1\nlet b = 2|") == "```\n|let a = 1\nlet b = 2|\n```")
        #expect(apply(.code, "```\n|let a = 1\nlet b = 2|\n```") == "|let a = 1\nlet b = 2|")
        #expect(apply(.code, "run |a\nb| now") == "run \n```\n|a\nb|\n```\n now")
    }

    @Test func buildsLinks() {
        #expect(apply(.link, "see |docs| now") == "see [docs](|url|) now")
        #expect(apply(.link, "see |") == "see [|](url)")
        #expect(apply(.link, "|https://example.com/a|") == "[|](https://example.com/a)")
        #expect(apply(.link, "|ftp://example.com|") == "[ftp://example.com](|url|)")
    }

    @Test func togglesTheHeadingOfTheCurrentLine() {
        #expect(apply(.heading, "one\ntw|o\nthree") == "one\n### tw|o\nthree")
        #expect(apply(.heading, "one\n### tw|o\nthree") == "one\ntw|o\nthree")
        #expect(apply(.heading, "# t|wo") == "t|wo")
        #expect(apply(.heading, "|") == "### |")
        #expect(apply(.heading, "#|## two") == "|two")
        #expect(apply(.heading, "say |hello|") == "### say |hello|")
    }

    @Test func togglesQuotesAndListsOnEverySelectedLine() {
        #expect(apply(.quote, "|one\ntwo|") == "|> one\n> two|")
        #expect(apply(.quote, "|> one\n> two|") == "|one\ntwo|")
        #expect(apply(.quote, "|> one\ntwo|") == "|> > one\n> two|")
        #expect(apply(.bulletedList, "|one\n\ntwo|") == "|- one\n\n- two|")
        #expect(apply(.numberedList, "o|ne\n\ntw|o\nthree") == "|1. one\n\n2. two|\nthree")
        #expect(apply(.numberedList, "|1. one\n2. two|") == "|one\ntwo|")
    }

    @Test func switchesListKindsAndKeepsIndentation() {
        #expect(apply(.numberedList, "|- one\n  * two|") == "|1. one\n  2. two|")
        #expect(apply(.bulletedList, "|1. one\n\t2) two|") == "|- one\n\t- two|")
        #expect(apply(.bulletedList, "  - o|ne") == "  o|ne")
    }

    @Test func excludesTheLineAfterATrailingNewline() {
        #expect(apply(.bulletedList, "|one\n|two") == "- |one\n|two")
        #expect(apply(.bulletedList, "one\n|") == "one\n- |")
    }

    @Test func clampsSelectionsOutsideTheText() {
        let edit = ComposerFormatter.edit(.bold, text: "hi", selection: NSRange(location: 9, length: 4))
        #expect(edit == ComposerEdit(range: NSRange(location: 2, length: 0), replacement: "****", selection: NSRange(location: 4, length: 0)))
    }
}
