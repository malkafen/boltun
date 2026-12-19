import BoltunKit
import SwiftUI

struct EditHistoryTarget: Identifiable {
    let id: String
    let account: UUID
    var inThread = false

    @MainActor
    func currentPost(in workspace: Workspace) -> Post? {
        let session = workspace.session
        guard session.client.cacheID == account, let post = session.posts[id],
              session.canViewEditHistory(of: post) else { return nil }
        return post
    }

    @MainActor
    func useText(_ version: MessageVersion, editAt: Int64, in workspace: Workspace) -> Bool {
        guard version.id != id, !workspace.isEditing(postId: id),
              let post = currentPost(in: workspace), post.editAt == editAt,
              workspace.session.channels[post.channelId]?.isArchived == false else { return false }
        if inThread {
            guard workspace.threadRootId == post.threadId else { return false }
        } else {
            guard workspace.session.currentChannelId == post.channelId else { return false }
        }
        let target = ComposerTarget(channelId: post.channelId, rootId: inThread ? post.threadId : "")
        return workspace.composer(for: target).beginHistoryEdit(post, message: version.message)
    }

    @MainActor
    func copyText(_ version: MessageVersion, editAt: Int64, in workspace: Workspace) {
        guard !version.message.isEmpty, currentPost(in: workspace)?.editAt == editAt else { return }
        workspace.pasteboard.clearContents()
        workspace.pasteboard.setString(version.message, forType: .string)
    }
}

struct EditHistorySheet: View {
    let workspace: Workspace
    let target: EditHistoryTarget
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: "Edit History") { dismiss() }
            if let post = target.currentPost(in: workspace) {
                EditHistoryContent(workspace: workspace, target: target, editAt: post.editAt)
                    .id(post.editAt)
            } else {
                ContentUnavailableView("Message unavailable", systemImage: "lock")
            }
        }
        .frame(width: 510, height: 410)
        .background(Theme.content)
        .preferredColorScheme(.dark)
        .onExitCommand { dismiss() }
    }
}

struct EditHistoryContent: View {
    let workspace: Workspace
    let target: EditHistoryTarget
    let editAt: Int64
    @State private var result: EditHistory?
    @State private var retry = 0

    var body: some View {
        VStack(spacing: 0) {
            switch result {
            case .versions(let versions):
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(versions) { version in
                            EditHistoryRow(workspace: workspace, target: target, editAt: editAt, version: version)
                        }
                    }
                }
            case .forbidden:
                ContentUnavailableView("You don’t have permission to view this history.", systemImage: "lock")
            case .unavailable:
                ContentUnavailableView("No edit history available", systemImage: "clock")
            case .failed:
                VStack(spacing: 12) {
                    Text("Couldn’t load edit history.").foregroundStyle(Theme.textSecondary)
                    Button("Retry") { retry += 1 }
                }
            case nil:
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: retry) {
            result = nil
            let history = await workspace.session.editHistory(postId: target.id)
            if !Task.isCancelled { result = history }
        }
    }
}

struct EditHistoryRow: View {
    let workspace: Workspace
    let target: EditHistoryTarget
    let editAt: Int64
    let version: MessageVersion
    @Environment(\.dismiss) private var dismiss
    @State private(set) var expanded: Bool
    @State private var editUnavailable = false

    init(workspace: Workspace, target: EditHistoryTarget, editAt: Int64, version: MessageVersion) {
        self.workspace = workspace
        self.target = target
        self.editAt = editAt
        self.version = version
        _expanded = State(initialValue: version.id == target.id)
    }

    var current: Bool { version.id == target.id }

    var title: String {
        current ? "Current" : version.isOriginal ? "Original" : "Edited"
    }

    var offersEdit: Bool {
        guard !current, !version.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let post = target.currentPost(in: workspace), post.editAt == editAt,
              workspace.session.channels[post.channelId]?.isArchived == false else { return false }
        return version.message != post.message
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").frame(width: 12)
                        Text(title).scaledFont(12, weight: .semibold).foregroundStyle(current ? Theme.link : Theme.textSecondary)
                        Text(TimeFormatting.format(version.timestamp.mattermostDate, "MMM d, yyyy 'at' h:mm:ss a", calendar: workspace.calendar))
                            .scaledFont(11.5).foregroundStyle(Theme.textSecondary)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(expanded ? "Collapse version" : "Expand version")
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                if !version.message.isEmpty {
                    IconButton(systemName: "doc.on.doc", help: "Copy Text") {
                        target.copyText(version, editAt: editAt, in: workspace)
                    }
                    .accessibilityLabel("Copy Text")
                }
                if offersEdit {
                    Button("Use Text in Editor") {
                        if target.useText(version, editAt: editAt, in: workspace) {
                            dismiss()
                        } else {
                            editUnavailable = true
                        }
                    }
                    .controlSize(.small)
                    .help("Review this text before saving. Attachments stay unchanged.")
                }
            }
            if editUnavailable {
                Text("The editor is busy or unavailable. Finish editing or copy the text.")
                    .scaledFont(12).foregroundStyle(Theme.warning)
            }
            if expanded {
                if !version.message.isEmpty {
                    Text(verbatim: version.message)
                        .scaledFont(13.5)
                        .foregroundStyle(Theme.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(version.filenames.enumerated()), id: \.offset) { _, name in
                    Label(name, systemImage: "paperclip").scaledFont(12).foregroundStyle(Theme.textSecondary)
                }
                if version.message.isEmpty && version.filenames.isEmpty {
                    Text("No text").scaledFont(12).foregroundStyle(Theme.textSecondary)
                }
            }
        }
        .padding(16)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.separator).frame(height: 1) }
    }
}
