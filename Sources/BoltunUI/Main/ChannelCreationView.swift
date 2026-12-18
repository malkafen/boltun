import BoltunKit
import SwiftUI

@MainActor
@Observable
final class ChannelCreationModel {
    let team: Team
    private let session: ServerSession
    private let account: UUID
    var displayName = "" {
        didSet {
            if !hasCustomName { name = ChannelCreation.suggestedName(for: displayName) }
            error = nil
        }
    }
    private(set) var name = ""
    private(set) var hasCustomName = false
    var purpose = "" { didSet { error = nil } }
    var isPrivate = false { didSet { error = nil } }
    private(set) var submitting = false
    private(set) var error: String?

    init(team: Team, session: ServerSession) {
        self.team = team
        self.session = session
        account = session.client.cacheID
    }

    func editName(_ newName: String) {
        hasCustomName = true
        name = newName.lowercased()
        error = nil
    }

    func resetName() {
        hasCustomName = false
        name = ChannelCreation.suggestedName(for: displayName)
        error = nil
    }

    var request: ChannelCreation {
        ChannelCreation(teamId: team.id, displayName: displayName, name: name, purpose: purpose, isPrivate: isPrivate)
    }

    var canCreate: Bool {
        !submitting && session.currentTeamId == team.id && account == session.client.cacheID && request.validationError == nil
    }

    func create() async -> Bool {
        guard canCreate else { return false }
        submitting = true
        defer { submitting = false }
        error = nil
        do {
            try await session.createChannel(request)
            return !Task.isCancelled && account == session.client.cacheID && session.currentTeamId == team.id
        } catch {
            if !APIError.isCancellation(error) { self.error = APIError.wrap(error).localizedDescription }
            return false
        }
    }
}

struct ChannelCreationView: View {
    @Bindable var model: ChannelCreationModel
    let back: () -> Void
    let onCreated: () -> Void
    @State private var task: Task<Void, Never>?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Channel").scaledFont(17, weight: .bold)
            Text(model.team.displayName).foregroundStyle(Theme.textSecondary).lineLimit(1)
            Picker("Visibility", selection: $model.isPrivate) {
                Label("Public", systemImage: "globe").tag(false)
                Label("Private", systemImage: "lock").tag(true)
            }
            .pickerStyle(.segmented)
            Text(model.isPrivate ? "Only invited members can join." : "Anyone on this team can join.")
                .foregroundStyle(Theme.textSecondary)
            Text("Channel name").scaledFont(13, weight: .semibold)
            TextField("Project updates", text: $model.displayName)
                .focused($focused)
            Text("Channel URL").scaledFont(13, weight: .semibold)
            HStack(spacing: 4) {
                Text("/\(model.team.name)/channels/").foregroundStyle(Theme.textSecondary).lineLimit(1)
                TextField("project-updates", text: Binding(get: { model.name }, set: { model.editName($0) }))
                if model.hasCustomName {
                    IconButton(systemName: "arrow.counterclockwise", help: "Use channel name", action: { model.resetName() })
                }
            }
            Text("Purpose (optional)").scaledFont(13, weight: .semibold)
            TextField("What is this channel for?", text: $model.purpose, axis: .vertical)
                .lineLimit(2...3)
            if let message = model.error ?? (model.displayName.isEmpty ? nil : model.request.validationError) {
                Text(message).scaledFont(12).foregroundStyle(Theme.warning).lineLimit(2).help(message)
            }
            Spacer(minLength: 0)
            HStack {
                Button("Back", action: back).keyboardShortcut(.cancelAction)
                Spacer()
                if model.submitting { ProgressView().controlSize(.small) }
                Button("Create Channel") {
                    task = Task {
                        if await model.create() { onCreated() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.canCreate)
            }
        }
        .disabled(model.submitting)
        .interactiveDismissDisabled(model.submitting)
        .onAppear { focused = true }
        .onDisappear { task?.cancel() }
    }
}
