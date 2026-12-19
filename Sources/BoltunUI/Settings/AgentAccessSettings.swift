import AppKit
import BoltunKit
import Observation

@MainActor
@Observable
final class AgentAccessSettings {
    let model: AppModel
    var serverId: UUID? {
        didSet {
            if oldValue != serverId {
                channelIds.removeAll()
                includeDirect = false
                filter = ""
            }
        }
    }
    var channelIds = Set<String>()
    var includeDirect = false {
        didSet {
            if !includeDirect {
                channelIds = channelIds.filter { session?.channels[$0]?.type.isDirectOrGroup == false }
            }
        }
    }
    var filter = ""
    var mode = AgentMode.newMessages
    var mentions = true
    var triggers = ""
    var address = "127.0.0.1" {
        didSet { if oldValue != address { trustedNetwork = false } }
    }
    var trustedNetwork = false
    var port = "18765"
    var minutes = 60
    private(set) var expires: Date?
    private(set) var error: String?
    private(set) var busy = false
    private(set) var copied = false
    private(set) var invitation: String?
    @ObservationIgnored private var reader: AgentReader?
    @ObservationIgnored private let listener = AgentHTTPServer()
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private let pasteboard: NSPasteboard
    @ObservationIgnored private var copyVersion: Int?

    init(model: AppModel, pasteboard: NSPasteboard = .general) {
        self.model = model
        self.pasteboard = pasteboard
        serverId = model.selectedServerId
    }

    var session: ServerSession? { serverId.flatMap { model.session(for: $0) } }
    var running: Bool { invitation != nil }
    var keywords: [String] {
        triggers.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var channels: [Channel] {
        guard let session, session.connection == .connected else { return [] }
        return session.channels.values.filter { channel in
            !channel.isArchived && session.members[channel.id]?.userId == session.myId &&
            (includeDirect || !channel.type.isDirectOrGroup)
        }.sorted { session.displayName(channel: $0).localizedStandardCompare(session.displayName(channel: $1)) == .orderedAscending }
    }

    var validation: String? {
        if session?.connection != .connected { return "Choose a connected server." }
        guard let session, !channelIds.isEmpty, channelIds.allSatisfy({ id in
            guard let channel = session.channels[id] else { return false }
            return !channel.isArchived && session.members[id]?.userId == session.myId &&
                (includeDirect || !channel.type.isDirectOrGroup)
        }) else { return "Select at least one available channel." }
        if mode == .triggered && !mentions && keywords.isEmpty { return "Add a keyword or enable mentions." }
        if !AgentHTTPServer.validAddress(address) { return "Enter a specific local IPv4 address." }
        if !address.hasPrefix("127.") && !trustedNetwork { return "Confirm network access under Connection." }
        if UInt16(port) == nil { return "Enter a port from 0 to 65535." }
        return nil
    }

    func start() async {
        guard !busy, !running, validation == nil, let session, let port = UInt16(port),
              let server = model.servers.first(where: { $0.id == serverId }),
              let access = AgentReader(session: session, serverName: server.name, channels: channelIds,
                                       mode: mode, keywords: keywords, mentions: mentions) else { return }
        error = nil
        busy = true
        defer { busy = false }
        reader = access
        access.onRevoke = { [weak self] in self?.stop() }
        listener.onFailure = { [weak self] in
            self?.stop()
            self?.error = "Connection closed. Start sharing again."
        }
        let token = UUID().uuidString + UUID().uuidString
        do {
            let bound = try await listener.start(address: address, port: port, token: token) { method, path, body in
                await access.handle(method: method, path: path, body: body)
            }
            guard reader === access, access.active else { stop(); return }
            invitation = "http://\(address):\(bound)/instructions#\(token)"
            let duration = minutes * 60
            expires = Date().addingTimeInterval(TimeInterval(duration))
            timer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(duration))
                if !Task.isCancelled { self?.stop() }
            }
            copyLink()
        } catch {
            guard reader === access else { return }
            stop()
            self.error = "Could not listen. Check the Mac’s IP address and try another port."
        }
    }

    func copyLink() {
        guard let invitation else { return }
        pasteboard.clearContents()
        pasteboard.declareTypes([.string, .init("org.nspasteboard.ConcealedType"), .init("org.nspasteboard.TransientType")], owner: nil)
        copied = pasteboard.setString(invitation, forType: .string)
        copyVersion = pasteboard.changeCount
        error = copied ? nil : "Could not copy the link. Try again."
    }

    func stop() {
        timer?.cancel()
        timer = nil
        listener.stop()
        reader?.onRevoke = nil
        reader?.revoke()
        reader = nil
        if copyVersion == pasteboard.changeCount { pasteboard.clearContents() }
        copyVersion = nil
        copied = false
        trustedNetwork = false
        invitation = nil
        expires = nil
        error = nil
    }
}
