import BoltunKit
import SwiftUI

struct AgentSettingsView: View {
    @Bindable var settings: AgentAccessSettings

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("Server", selection: $settings.serverId) {
                        Text("Select a server").tag(UUID?.none)
                        ForEach(settings.model.servers) { server in
                            Text(server.name).tag(Optional(server.id))
                        }
                    }
                    Picker("Access", selection: $settings.mode) {
                        ForEach(AgentMode.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    if settings.mode == .triggered {
                        Toggle("Direct @mentions of me", isOn: $settings.mentions)
                        TextField("Keywords", text: $settings.triggers, prompt: Text("incident, deploy"))
                    }
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
                Section("Channels · \(settings.channelIds.count) selected") {
                    Toggle("Show direct and group messages", isOn: $settings.includeDirect)
                    TextField("Filter channels", text: $settings.filter)
                    if let session = settings.session {
                        channelList(session)
                    }
                }
                Section("Connection") {
                    TextField("Mac IPv4 address", text: $settings.address)
                    TextField("Port (0 for automatic)", text: $settings.port)
                    Picker("Link expires after", selection: $settings.minutes) {
                        Text("15 minutes").tag(15)
                        Text("1 hour").tag(60)
                        Text("8 hours").tag(480)
                    }
                    if !settings.address.hasPrefix("127.") {
                        Label("Unencrypted HTTP. Use only on a trusted network, or use 127.0.0.1 with an SSH tunnel.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                        Toggle("Allow unencrypted access on this network", isOn: $settings.trustedNetwork)
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(settings.running || settings.busy)
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    if let error = settings.error {
                        Text(error).foregroundStyle(Theme.error)
                    } else if let expires = settings.expires {
                        Label("Sharing until \(expires.formatted(date: .omitted, time: .shortened))", systemImage: "checkmark.shield")
                            .foregroundStyle(.green)
                        Text(settings.copied ? "Link copied. Share it only with your agent." : "Keep the link private.")
                    } else {
                        Text(settings.validation ?? "Anyone with the link can read the selected messages.")
                        Text("Read-only · Stops when Boltun quits").foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
                Spacer()
                if settings.running {
                    Button("Stop", role: .destructive) { settings.stop() }
                    Button("Copy Link") { settings.copyLink() }
                } else {
                    Button("Start & Copy Link") { Task { await settings.start() } }
                        .disabled(settings.validation != nil || settings.busy)
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(16)
            .background(.background)
        }
        .onAppear {
            if settings.serverId == nil { settings.serverId = settings.model.selectedServerId }
        }
    }

    private var detail: String {
        switch settings.mode {
        case .newMessages: "Only messages received live after sharing starts. No earlier history."
        case .triggered: "Only new messages matching a mention or any comma-separated phrase. Matching ignores case."
        case .history: "Includes earlier messages, search, unread messages, mentions and threads."
        }
    }

    private func channelList(_ session: ServerSession) -> some View {
        let channels = settings.channels.filter {
            settings.filter.isEmpty || session.displayName(channel: $0).localizedCaseInsensitiveContains(settings.filter)
        }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if channels.isEmpty { Text("No matching channels").foregroundStyle(.secondary) }
                ForEach(channels) { channel in
                    Toggle(isOn: Binding(
                        get: { settings.channelIds.contains(channel.id) },
                        set: { selected in
                            if selected { settings.channelIds.insert(channel.id) }
                            else { settings.channelIds.remove(channel.id) }
                        }
                    )) {
                        HStack {
                            Text(session.displayName(channel: channel))
                            Spacer()
                            if channel.type == .private { Image(systemName: "lock") }
                            Text(session.teams.first { $0.id == channel.teamId }?.displayName ?? "Direct / group")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            }
            .padding(4)
        }
        .frame(height: 110)
    }
}
