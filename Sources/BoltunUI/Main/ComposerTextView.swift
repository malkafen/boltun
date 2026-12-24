import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum ComposerKeyMapper {
    static func key(for selector: Selector) -> ComposerKey? {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), #selector(NSResponder.insertLineBreak(_:)):
            return .enter
        case #selector(NSResponder.moveUp(_:)): return .up
        case #selector(NSResponder.moveDown(_:)): return .down
        case #selector(NSResponder.insertTab(_:)): return .tab
        case #selector(NSResponder.cancelOperation(_:)): return .escape
        default: return nil
        }
    }

    static func modifiers(_ flags: NSEvent.ModifierFlags) -> ComposerKeyModifiers {
        var result: ComposerKeyModifiers = []
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.control) { result.insert(.control) }
        return result
    }

    static func modifiers(for selector: Selector, flags: NSEvent.ModifierFlags) -> ComposerKeyModifiers {
        var result = modifiers(flags)
        if selector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) { result.insert(.option) }
        if selector == #selector(NSResponder.insertLineBreak(_:)) { result.insert(.control) }
        return result
    }
}

enum PasteContent: Equatable {
    case files([URL])
    case image(Data)
    case text
}

enum PasteboardReader {
    static func content(of pasteboard: NSPasteboard) -> PasteContent {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return .files(urls)
        }
        let string = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if string.isEmpty || ComposerFormatter.isWebAddress(string), let png = pngData(of: pasteboard) { return .image(png) }
        return .text
    }

    private static func pngData(of pasteboard: NSPasteboard) -> Data? {
        if let png = pasteboard.data(forType: .png) { return png }
        guard let tiff = pasteboard.data(forType: .tiff), let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

final class ComposerNSTextView: NSTextView {
    var onFiles: (([URL]) -> Void)?
    var onImage: ((Data) -> Void)?
    var onFormat: ((ComposerFormat) -> Void)?
    var pasteboard: NSPasteboard = .general

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        let inherited = super.readablePasteboardTypes
        return inherited + [.fileURL, .png, .tiff].filter { !inherited.contains($0) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isEditable, window?.firstResponder === self, let onFormat, let format = ComposerFormat.matching(event) else {
            return super.performKeyEquivalent(with: event)
        }
        onFormat(format)
        return true
    }

    override func paste(_ sender: Any?) {
        switch PasteboardReader.content(of: pasteboard) {
        case .files(let urls): onFiles?(urls)
        case .image(let data): onImage?(data)
        case .text:
            if let string = pasteboard.string(forType: .string) { insertText(string, replacementRange: selectedRange()) }
        }
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        switch PasteboardReader.content(of: sender.draggingPasteboard) {
        case .files(let urls): onFiles?(urls)
        case .image(let data): onImage?(data)
        case .text: return super.performDragOperation(sender)
        }
        return true
    }
}

struct ComposerTextView: NSViewRepresentable {
    let state: ComposerState
    var fontSize: CGFloat = 13.5

    static let minHeight: CGFloat = 20
    static let maxHeight: CGFloat = 220

    func makeCoordinator() -> Coordinator { Coordinator(state: state) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        let textView = ComposerNSTextView(frame: .zero)
        textView.isEditable = !state.isPreviewing
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.textColor = NSColor.white.withAlphaComponent(0.92)
        textView.insertionPointColor = .white
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        Self.applyPreferences(to: textView, fontSize: fontSize * context.environment.interfaceScale.text, spellChecking: context.environment.spellChecking)
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.delegate = context.coordinator
        context.coordinator.textView = textView
        context.coordinator.applyText()
        let state = state
        textView.onFiles = { urls in state.attach(fileURLs: urls) }
        textView.onImage = { data in state.attach(data: data, filename: "Pasted image.png", mimeType: "image/png") }
        let coordinator = context.coordinator
        textView.onFormat = { format in state.format(format) }
        state.onFormat = { [weak coordinator] format in coordinator?.apply(format) }
        scrollView.documentView = textView
        context.coordinator.appliedFocus = state.focusRevision
        DispatchQueue.main.async {
            if !state.isPreviewing { textView.window?.makeFirstResponder(textView) }
            context.coordinator.updateHeight()
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        guard let textView = coordinator.textView else { return }
        if textView.isEditable == state.isPreviewing { textView.isEditable = !state.isPreviewing }
        if Self.applyPreferences(to: textView, fontSize: fontSize * context.environment.interfaceScale.text, spellChecking: context.environment.spellChecking) {
            coordinator.updateHeight()
        }
        if coordinator.appliedRevision != state.textRevision {
            coordinator.applyText()
            coordinator.updateHeight()
        }
        if coordinator.appliedFocus != state.focusRevision {
            coordinator.appliedFocus = state.focusRevision
            DispatchQueue.main.async {
                guard !state.isPreviewing else { return }
                textView.window?.makeFirstResponder(textView)
                textView.scrollRangeToVisible(textView.selectedRange())
            }
        }
    }

    @discardableResult
    static func applyPreferences(to textView: NSTextView, fontSize: CGFloat, spellChecking: Bool) -> Bool {
        if textView.isContinuousSpellCheckingEnabled != spellChecking {
            textView.isContinuousSpellCheckingEnabled = spellChecking
            if !spellChecking, let storage = textView.textStorage {
                textView.layoutManager?.removeTemporaryAttribute(.spellingState, forCharacterRange: NSRange(location: 0, length: storage.length))
            }
        }
        guard textView.font?.pointSize != fontSize else { return false }
        let font = NSFont.systemFont(ofSize: fontSize)
        textView.font = font
        textView.typingAttributes[.font] = font
        return true
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let state: ComposerState
        weak var textView: ComposerNSTextView?
        var appliedRevision = 0
        var appliedFocus = 0
        var isApplying = false

        init(state: ComposerState) {
            self.state = state
        }

        func applyText() {
            guard let textView else { return }
            isApplying = true
            defer { isApplying = false }
            appliedRevision = state.textRevision
            textView.string = state.text
            let location = max(0, min(state.cursor, state.text.utf16.count))
            textView.setSelectedRange(NSRange(location: location, length: 0))
        }

        func apply(_ format: ComposerFormat) {
            guard let textView, textView.isEditable else { return }
            textView.window?.makeFirstResponder(textView)
            let edit = ComposerFormatter.edit(format, text: textView.string, selection: textView.selectedRange())
            textView.breakUndoCoalescing()
            textView.insertText(edit.replacement, replacementRange: edit.range)
            textView.breakUndoCoalescing()
            textView.setSelectedRange(edit.selection)
            textView.scrollRangeToVisible(edit.selection)
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplying, let textView else { return }
            state.userEdited(text: textView.string, cursor: textView.selectedRange().location)
            appliedRevision = state.textRevision
            updateHeight()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isApplying, let textView else { return }
            state.userMovedCursor(textView.selectedRange().location)
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if state.isPreviewing {
                if selector == #selector(NSResponder.cancelOperation(_:)) { state.requestFocus() }
                return true
            }
            guard let key = ComposerKeyMapper.key(for: selector) else { return false }
            let modifiers = ComposerKeyMapper.modifiers(for: selector, flags: NSApplication.shared.currentEvent?.modifierFlags ?? [])
            let command = ComposerKeyRouter.command(for: key, modifiers: modifiers, context: state.keyContext)
            if command == .insertNewline {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            let handled = state.perform(command)
            if appliedRevision != state.textRevision {
                applyText()
                updateHeight()
            }
            return handled
        }

        func updateHeight() {
            guard let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer else { return }
            layoutManager.ensureLayout(for: container)
            let used = layoutManager.usedRect(for: container).height
            let lineHeight = textView.font.map { layoutManager.defaultLineHeight(for: $0) } ?? 0
            let height = min(ComposerTextView.maxHeight, max(ComposerTextView.minHeight, ceil(lineHeight), ceil(used)))
            if abs(state.editorHeight - height) > 0.5 { state.editorHeight = height }
        }
    }
}
