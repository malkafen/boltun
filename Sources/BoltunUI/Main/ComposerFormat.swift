import Foundation

enum ComposerFormat: String, CaseIterable, Sendable {
    case bold
    case italic
    case strikethrough
    case heading
    case link
    case code
    case quote
    case bulletedList
    case numberedList
}

struct ComposerEdit: Equatable, Sendable {
    var range: NSRange
    var replacement: String
    var selection: NSRange
}

enum ComposerFormatter {
    static func edit(_ format: ComposerFormat, text: String, selection: NSRange) -> ComposerEdit {
        let source = text as NSString
        let location = min(max(0, selection.location), source.length)
        let clamped = NSRange(location: location, length: min(max(0, selection.length), source.length - location))
        switch format {
        case .bold: return toggleMarker("**", in: source, selection: clamped)
        case .italic: return toggleMarker("*", in: source, selection: clamped)
        case .strikethrough: return toggleMarker("~~", in: source, selection: clamped)
        case .code: return toggleCode(in: source, selection: clamped)
        case .link: return insertLink(in: source, selection: clamped)
        case .heading, .quote, .bulletedList, .numberedList: return toggleLines(format, in: source, selection: clamped)
        }
    }

    private static func toggleMarker(_ marker: String, in source: NSString, selection: NSRange) -> ComposerEdit {
        let range = trimmed(selection, in: source)
        let selected = source.substring(with: range)
        let length = marker.utf16.count
        let outer = min(
            markerRun(marker, in: source.substring(to: range.location), fromEnd: true),
            markerRun(marker, in: source.substring(from: NSMaxRange(range)), fromEnd: false)
        )
        if isActive(marker, run: outer) {
            return ComposerEdit(
                range: NSRange(location: range.location - length, length: range.length + length * 2),
                replacement: selected,
                selection: NSRange(location: range.location - length, length: range.length)
            )
        }
        let inner = min(markerRun(marker, in: selected, fromEnd: false), markerRun(marker, in: selected, fromEnd: true))
        if inner * 2 < range.length, isActive(marker, run: inner) {
            let content = NSRange(location: range.location + length, length: range.length - length * 2)
            return ComposerEdit(
                range: range,
                replacement: source.substring(with: content),
                selection: NSRange(location: range.location, length: content.length)
            )
        }
        return ComposerEdit(
            range: range,
            replacement: marker + selected + marker,
            selection: NSRange(location: range.location + length, length: range.length)
        )
    }

    private static func isActive(_ marker: String, run: Int) -> Bool {
        switch marker {
        case "*": return run % 2 == 1
        case "`": return run == 1
        default: return run >= marker.utf16.count
        }
    }

    private static func markerRun(_ marker: String, in text: String, fromEnd: Bool) -> Int {
        guard let character = marker.first else { return 0 }
        return fromEnd ? text.reversed().prefix { $0 == character }.count : text.prefix { $0 == character }.count
    }

    private static func toggleCode(in source: NSString, selection: NSRange) -> ComposerEdit {
        let range = trimmed(selection, in: source)
        let selected = source.substring(with: range)
        guard selected.contains(where: \.isNewline) else { return toggleMarker("`", in: source, selection: range) }
        let opening = "```\n"
        let closing = "\n```"
        let before = source.substring(to: range.location)
        let after = source.substring(from: NSMaxRange(range))
        if before.hasSuffix(opening), after.hasPrefix(closing) {
            let start = range.location - opening.utf16.count
            return ComposerEdit(
                range: NSRange(location: start, length: range.length + opening.utf16.count + closing.utf16.count),
                replacement: selected,
                selection: NSRange(location: start, length: range.length)
            )
        }
        let prefix = (before.isEmpty || before.hasSuffix("\n") ? "" : "\n") + opening
        let suffix = closing + (after.isEmpty || after.hasPrefix("\n") ? "" : "\n")
        return ComposerEdit(
            range: range,
            replacement: prefix + selected + suffix,
            selection: NSRange(location: range.location + prefix.utf16.count, length: range.length)
        )
    }

    private static func insertLink(in source: NSString, selection: NSRange) -> ComposerEdit {
        let range = trimmed(selection, in: source)
        let selected = source.substring(with: range)
        if selected.isEmpty || isWebAddress(selected) {
            return ComposerEdit(
                range: range,
                replacement: "[](\(selected.isEmpty ? "url" : selected))",
                selection: NSRange(location: range.location + 1, length: 0)
            )
        }
        return ComposerEdit(
            range: range,
            replacement: "[\(selected)](url)",
            selection: NSRange(location: range.location + range.length + 3, length: 3)
        )
    }

    static func isWebAddress(_ text: String) -> Bool {
        guard !text.contains(where: \.isWhitespace), let url = URL(string: text), url.host() != nil else { return false }
        return ["http", "https"].contains(url.scheme?.lowercased())
    }

    private static func toggleLines(_ format: ComposerFormat, in source: NSString, selection: NSRange) -> ComposerEdit {
        var range = source.lineRange(for: selection)
        if range.length > 0, source.substring(with: range).hasSuffix("\n") { range.length -= 1 }
        let lines = source.substring(with: range).components(separatedBy: "\n")
        let hasContent = lines.contains { !isBlank($0) }
        let targets = lines.indices.filter { !hasContent || !isBlank(lines[$0]) }
        let removing = targets.allSatisfy { prefixRange(format, in: lines[$0]) != nil }
        var result = lines
        for (offset, index) in targets.enumerated() {
            result[index] = removing ? removePrefix(format, from: lines[index]) : addPrefix(format, to: lines[index], number: offset + 1)
        }
        let replacement = result.joined(separator: "\n")
        guard lines.count == 1 else {
            return ComposerEdit(range: range, replacement: replacement, selection: NSRange(location: range.location, length: replacement.utf16.count))
        }
        let shift = replacement.utf16.count - range.length
        let start = max(range.location, selection.location + shift)
        let end = max(start, NSMaxRange(selection) + shift)
        return ComposerEdit(range: range, replacement: replacement, selection: NSRange(location: start, length: end - start))
    }

    private static func addPrefix(_ format: ComposerFormat, to line: String, number: Int) -> String {
        switch format {
        case .heading: return "### " + removePrefix(.heading, from: line)
        case .quote: return "> " + line
        default:
            let plain = removePrefix(.numberedList, from: removePrefix(.bulletedList, from: line))
            let indent = plain.prefix { $0 == " " || $0 == "\t" }
            let marker = format == .numberedList ? "\(number). " : "- "
            return "\(indent)\(marker)\(plain.dropFirst(indent.count))"
        }
    }

    private static func removePrefix(_ format: ComposerFormat, from line: String) -> String {
        guard let range = prefixRange(format, in: line) else { return line }
        return line.replacingCharacters(in: range, with: "")
    }

    private static func prefixRange(_ format: ComposerFormat, in line: String) -> Range<String.Index>? {
        let pattern = switch format {
        case .heading: "^#{1,6} +"
        case .quote: "^> ?"
        case .bulletedList: "(?<=^|^[ \\t]{1,32})[-*+] +"
        case .numberedList: "(?<=^|^[ \\t]{1,32})[0-9]{1,9}[.)] +"
        default: "(?!)"
        }
        return line.range(of: pattern, options: .regularExpression)
    }

    private static func isBlank(_ line: String) -> Bool {
        line.allSatisfy(\.isWhitespace)
    }

    private static func trimmed(_ range: NSRange, in source: NSString) -> NSRange {
        let selected = source.substring(with: range)
        let leading = selected.prefix { $0.isWhitespace }.utf16.count
        guard leading < range.length else { return NSRange(location: range.location, length: 0) }
        let trailing = selected.reversed().prefix { $0.isWhitespace }.reduce(0) { $0 + $1.utf16.count }
        return NSRange(location: range.location + leading, length: range.length - leading - trailing)
    }
}
