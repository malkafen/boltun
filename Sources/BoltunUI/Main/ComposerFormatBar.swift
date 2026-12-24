import AppKit
import SwiftUI

extension ComposerFormat {
    var title: String {
        switch self {
        case .bold: return "Bold"
        case .italic: return "Italic"
        case .strikethrough: return "Strikethrough"
        case .heading: return "Heading"
        case .link: return "Link"
        case .code: return "Code"
        case .quote: return "Quote"
        case .bulletedList: return "Bulleted list"
        case .numberedList: return "Numbered list"
        }
    }

    var systemImage: String {
        switch self {
        case .bold: return "bold"
        case .italic: return "italic"
        case .strikethrough: return "strikethrough"
        case .heading: return "h.square"
        case .link: return "link"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .quote: return "text.quote"
        case .bulletedList: return "list.bullet"
        case .numberedList: return "list.number"
        }
    }

    var key: String {
        switch self {
        case .bold: return "b"
        case .italic: return "i"
        case .strikethrough: return "x"
        case .heading: return "3"
        case .link: return "k"
        case .code: return "c"
        case .quote: return "9"
        case .bulletedList: return "8"
        case .numberedList: return "7"
        }
    }

    var modifiers: ComposerKeyModifiers {
        switch self {
        case .bold, .italic: return [.command]
        case .strikethrough: return [.shift, .command]
        default: return [.option, .command]
        }
    }

    var help: String {
        let symbols = (modifiers.contains(.option) ? "⌥" : "") + (modifiers.contains(.shift) ? "⇧" : "") + "⌘"
        return "\(title) (\(symbols)\(key.uppercased()))"
    }

    static func matching(_ event: NSEvent) -> ComposerFormat? {
        let modifiers = ComposerKeyMapper.modifiers(event.modifierFlags)
        guard modifiers.contains(.command) else { return nil }
        let keys = [event.characters(byApplyingModifiers: .command), event.charactersIgnoringModifiers].compactMap { $0?.lowercased() }
        return allCases.first { $0.modifiers == modifiers && keys.contains($0.key) }
    }
}

struct ComposerFormatBar: View {
    @Environment(\.interfaceScale) private var scale
    let state: ComposerState

    private static let groups: [[ComposerFormat]] = [
        [.bold, .italic, .strikethrough, .heading],
        [.link, .code, .quote, .bulletedList, .numberedList],
    ]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Self.groups, id: \.self) { group in
                ForEach(group, id: \.self) { format in
                    IconButton(systemName: format.systemImage, help: format.help) { state.format(format) }
                        .accessibilityLabel(format.title)
                }
                Rectangle()
                    .fill(Theme.border)
                    .frame(width: 1, height: scale.size(16))
                    .padding(.horizontal, 3)
            }
        }
    }
}

struct ComposerFormatMenu: View {
    @Environment(\.interfaceScale) private var scale
    let state: ComposerState

    var body: some View {
        Menu {
            ForEach(ComposerFormat.allCases, id: \.self) { format in
                Button { state.format(format) } label: { Label(format.help, systemImage: format.systemImage) }
            }
        } label: {
            Image(systemName: "textformat")
                .font(.system(size: scale.size(13), weight: .medium))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: scale.size(28), height: scale.size(28))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Formatting")
        .accessibilityLabel("Formatting")
    }
}
