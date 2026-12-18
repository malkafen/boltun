import BoltunKit
import SwiftUI

struct EditHistoryTarget: Identifiable {
    let id: String
    let account: UUID
}

struct EditHistorySheet: View {
    let workspace: Workspace
    let target: EditHistoryTarget
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let session = workspace.session
        VStack(spacing: 0) {
            PaneHeader(title: "Edit History") { dismiss() }
            if session.client.cacheID == target.account, let post = session.posts[target.id], session.canViewEditHistory(of: post) {
                EditHistoryContent(workspace: workspace, postId: target.id)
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
    let postId: String
    @State private var result: EditHistory?
    @State private var retry = 0

    var body: some View {
        VStack(spacing: 0) {
            switch result {
            case .versions(let versions):
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(versions) { version in
                            EditHistoryRow(version: version, current: version.id == postId, calendar: workspace.calendar)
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
            let history = await workspace.session.editHistory(postId: postId)
            if !Task.isCancelled { result = history }
        }
    }
}

struct EditHistoryRow: View {
    let version: MessageVersion
    let current: Bool
    let calendar: Calendar

    var title: String {
        current ? "Current" : version.isOriginal ? "Original" : "Edited"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).scaledFont(12, weight: .semibold).foregroundStyle(current ? Theme.link : Theme.textSecondary)
                Spacer()
                Text(TimeFormatting.format(version.timestamp.mattermostDate, "MMM d, yyyy 'at' h:mm:ss a", calendar: calendar))
                    .scaledFont(11.5).foregroundStyle(Theme.textSecondary)
            }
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
        .padding(16)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.separator).frame(height: 1) }
    }
}
