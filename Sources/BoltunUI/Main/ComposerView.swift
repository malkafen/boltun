import AppKit
import BoltunKit
import SwiftUI

struct ComposerView: View {
    @Environment(\.interfaceScale) private var scale
    let state: ComposerState
    let workspace: Workspace
    var placeholder: String
    @State private var emojiShown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let reply = state.ephemeralReply {
                EphemeralReplyView(post: reply, workspace: workspace)
            }
            if state.hasDeferredPost {
                HStack {
                    Text("A message failed to send. Restore it into an empty composer.").foregroundStyle(Theme.warning)
                    Button("Restore") { state.restoreDeferredPost() }.disabled(!state.canRestoreDeferredPost)
                }
                .scaledFont(11.5)
                .padding(.bottom, 5)
            }
            if let warning = state.commandWarning {
                Text(warning).scaledFont(11.5).foregroundStyle(Theme.warning).padding(.bottom, 5)
            }
            if state.editingPostId != nil {
                HStack(spacing: 6) {
                    Image(systemName: "pencil")
                    Text("Editing message").fontWeight(.semibold)
                    if !state.isPreviewing {
                        Text("· Esc to cancel, Enter to save").foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Button("Cancel") { state.cancelEdit() }.buttonStyle(.plain).foregroundStyle(Theme.link)
                    }
                }
                .scaledFont(11.5)
                .foregroundStyle(Theme.warning)
                .padding(.horizontal, 4)
                .padding(.bottom, 5)
            }
            if state.burnOnReadUnavailable {
                HStack {
                    Text("Burn on read is no longer available.").foregroundStyle(Theme.warning)
                    Button("Turn off burn on read") { state.setBurnOnRead(false) }.disabled(state.isPreviewing)
                }
                .scaledFont(11.5)
            }
            if state.hasReadInfoLabels { ComposerReadInfoLabels(state: state).disabled(state.isPreviewing) }
            VStack(alignment: .leading, spacing: 8) {
                if state.editingPostId == nil && !state.uploads.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(state.uploads) { upload in
                                UploadChip(upload: upload, onPreview: { file in
                                    let files = state.uploads.compactMap(\.fileInfo)
                                    Task { await workspace.previewChannelFile(file, gallery: files) }
                                }) { state.removeUpload(upload.id) }
                                .disabled(state.isPreviewing)
                            }
                        }
                    }
                }
                ZStack(alignment: .topLeading) {
                    ComposerTextView(state: state)
                        .frame(height: state.isPreviewing ? 0 : state.editorHeight)
                        .clipped()
                        .allowsHitTesting(!state.isPreviewing)
                        .accessibilityHidden(state.isPreviewing)
                    if let preview = state.preview {
                        ComposerPreview(blocks: preview, resume: state.requestFocus)
                    } else if state.text.isEmpty {
                        Text(placeholder)
                            .scaledFont(13.5)
                            .foregroundStyle(Theme.textSecondary)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                    }
                }
                ViewThatFits(in: .horizontal) {
                    toolbar { ComposerFormatBar(state: state) }
                    toolbar { ComposerFormatMenu(state: state) }
                }
                .disabled(state.isPreviewing)
                .opacity(state.isPreviewing ? 0.5 : 1)
            }
            .padding(.horizontal, 12)
            .padding(.top, scale.size(10))
            .padding(.bottom, scale.size(6))
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.inputBackground))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(state.editingPostId == nil ? Theme.border : Theme.warning.opacity(0.6)))
            .overlay(alignment: .top) {
                if state.hasSuggestions && !state.isPreviewing {
                    Color.clear
                        .frame(height: 0)
                        .overlay(alignment: .bottom) {
                            AutocompletePopup(state: state, client: workspace.session.client)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.bottom, 6)
                        }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .onChange(of: state.isSlashCommand ? state.commandScope : nil, initial: true) {
            if state.isSlashCommand { state.refreshQuery() }
        }
        .onDisappear {
            if state.query?.kind == .command { state.clearSuggestions() }
        }
    }

    private func toolbar(@ViewBuilder formatting: () -> some View) -> some View {
        HStack(spacing: 2) {
            formatting()
            if state.canAttach {
                IconButton(systemName: "paperclip", help: "Attach files") { pickFiles() }
            }
            IconButton(systemName: "face.smiling", help: "Emoji") { emojiShown = true }
                .popover(isPresented: $emojiShown, arrowEdge: .top) {
                    EmojiPicker(workspace: workspace) { name in
                        emojiShown = false
                        workspace.recordEmoji(name)
                        state.insert(":\(name): ")
                    }
                }
            if state.supportsPriority { PostPriorityPickerButton(state: state) }
            if state.supportsBurnOnRead { BurnOnReadToggleButton(state: state) }
            IconButton(systemName: "eye", help: "Preview Markdown") {
                state.showPreview(context: workspace.markupContext())
            }
            .accessibilityLabel("Preview Markdown")
            .disabled(state.previewText == nil)
            Spacer(minLength: 8)
            if state.showsLimit {
                Text("\(state.remaining)")
                    .scaledFont(11, weight: .medium)
                    .monospacedDigit()
                    .foregroundStyle(state.isOverLimit ? Theme.mention : Theme.textSecondary)
                    .help("Maximum \(state.maxLength) characters")
                    .padding(.trailing, 6)
            }
            Button { state.submit() } label: {
                Image(systemName: state.editingPostId == nil ? "paperplane.fill" : "checkmark")
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(state.canSend ? .white : Theme.textSecondary)
                    .frame(width: scale.size(32), height: scale.size(26))
                    .background(RoundedRectangle(cornerRadius: 5).fill(state.canSend ? Theme.accent : Color.white.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .disabled(!state.canSend)
            .help(state.isSlashCommand ? "Run command (Enter)" : state.editingPostId == nil ? "Send (Enter)" : "Save (Enter)")
        }
    }

    func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in state.attach(fileURLs: urls) }
        }
    }
}

private struct EphemeralReplyView: View {
    let post: Post
    let workspace: Workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("Only visible to you", systemImage: "eye.slash")
                    .scaledFont(11.5)
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                IconButton(systemName: "xmark", help: "Dismiss") {
                    workspace.session.dismissEphemeral(id: post.id)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if !post.message.isEmpty {
                        let blocks = workspace.renderCache.blocks(for: post, context: workspace.markupContext())
                        MessageBody(blocks: blocks, client: workspace.session.client)
                    }
                    if !post.attachments.isEmpty { AttachmentsView(attachments: post.attachments) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 140)
            .fixedSize(horizontal: false, vertical: true)
            .id(post.id)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.popover))
        .padding(.bottom, 6)
    }
}

struct UploadChip: View {
    let upload: PendingUpload
    let onPreview: (FileInfo) -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            if let file = upload.fileInfo {
                Button { onPreview(file) } label: { details }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .help("Preview \(upload.filename)")
            } else {
                details
            }
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.textSecondary)
            }
            .buttonStyle(.plain)
            .help("Remove")
        }
        .foregroundStyle(Theme.textPrimary)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.06)))
    }

    private var details: some View {
        HStack(spacing: 8) {
            Group {
                switch upload.state {
                case .uploading: ProgressView().controlSize(.small)
                case .uploaded: Image(systemName: "doc.fill").foregroundStyle(Theme.accent)
                case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.mention)
                }
            }
            .frame(width: 18)
            VStack(alignment: .leading, spacing: 0) {
                Text(upload.filename).scaledFont(12, weight: .semibold).lineLimit(1).truncationMode(.middle)
                Text(upload.state == .failed ? "Upload failed" : upload.state == .uploading ? "Uploading…" : FileSizeText.text(upload.size))
                    .scaledFont(10.5)
                    .foregroundStyle(upload.state == .failed ? Theme.mention : Theme.textSecondary)
            }
            .frame(maxWidth: 160, alignment: .leading)
        }
        .contentShape(Rectangle())
    }
}

struct AutocompletePopup: View {
    let state: ComposerState
    let client: APIClient

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .scaledFont(10.5, weight: .semibold)
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(state.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                            row(suggestion, selected: index == state.selectedIndex)
                                .id(suggestion.id)
                                .contentShape(Rectangle())
                                .onTapGesture { state.accept(suggestion) }
                        }
                    }
                }
                .frame(maxHeight: 260)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: state.selectedIndex) { _, index in
                    if state.suggestions.indices.contains(index) { proxy.scrollTo(state.suggestions[index].id) }
                }
            }
        }
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.popover))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border))
        .shadow(color: .black.opacity(0.4), radius: 10, y: 3)
    }

    var title: String {
        switch state.query?.kind {
        case .user: return "PEOPLE"
        case .channel: return "CHANNELS"
        case .emoji: return "EMOJI"
        case .command: return "COMMANDS"
        case nil: return ""
        }
    }

    func row(_ suggestion: AutocompleteSuggestion, selected: Bool) -> some View {
        HStack(spacing: 8) {
            switch suggestion.kind {
            case .user:
                if let userId = suggestion.userId {
                    Avatar(url: client.profileImageURL(userId: userId), client: client, name: suggestion.title.replacingOccurrences(of: "@", with: ""), size: 20)
                } else {
                    Image(systemName: "megaphone").frame(width: 20)
                }
            case .channel:
                Image(systemName: "globe").frame(width: 20).foregroundStyle(Theme.textSecondary)
            case .command:
                Image(systemName: "terminal").frame(width: 20).foregroundStyle(Theme.textSecondary)
            case .emoji:
                EmojiGlyphView(name: suggestion.title.trimmingCharacters(in: CharacterSet(charactersIn: ":")), glyph: suggestion.glyph, customEmojiId: suggestion.customEmojiId, client: client, size: 16)
                    .frame(width: 20)
            }
            Text(suggestion.title).scaledFont(13, weight: .semibold).foregroundStyle(Theme.textPrimary).lineLimit(1)
            Text(suggestion.subtitle).scaledFont(12).foregroundStyle(Theme.textSecondary).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 30)
        .background(selected ? Theme.accent.opacity(0.28) : .clear)
    }
}
