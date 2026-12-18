import CryptoKit
import Darwin
import Foundation

extension UserStorage {
    func draftFile(serverId: UUID) -> URL {
        dataDirectory.appending(path: "drafts-\(serverId.uuidString).json")
    }

    func removeDrafts(serverId: UUID) throws {
        if unlink(draftFile(serverId: serverId).path) != 0, errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}

@MainActor
final class TextDrafts {
    struct Target: Hashable, Codable {
        let userId: String
        let channelId: String
        let rootId: String
    }

    private struct Document: Codable {
        let server: Data
        let entries: [Target: String]
    }

    private let serverFingerprint: Data
    private let storage: UserStorage
    private let serverId: UUID
    private var entries: [Target: String] = [:]
    private var dirty = false
    private var pending: Task<Void, Never>?
    private let onError: () -> Void
    var debounce: Duration = .milliseconds(450)

    init(storage: UserStorage, server: ServerConfig, onError: @escaping () -> Void) throws {
        self.storage = storage
        serverId = server.id
        serverFingerprint = Data(SHA256.hash(data: Data(server.url.absoluteString.utf8)))
        self.onError = onError
        let url = storage.draftFile(serverId: serverId)
        if FileManager.default.fileExists(atPath: url.path) {
            let document = try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
            if document.server == serverFingerprint {
                entries = document.entries.filter { Self.allows($0.value) }
            }
        }
    }

    private static let credentialPattern = try? NSRegularExpression(
        pattern: #"(?i)(?:\b|_)(?:password|passwd|secret|token|api[_-]?key|authorization|\u043F\u0430\u0440\u043E\u043B\u044C)["']?\s*[:=]|\bbearer\s+\S|://[^/\s:]+:[^/\s]+@|-----BEGIN [A-Z ]*PRIVATE KEY"#
    )

    static func allows(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/"), let credentialPattern else { return false }
        return credentialPattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil
    }

    func text(for target: Target) -> String {
        entries[target] ?? ""
    }

    func update(_ text: String, for target: Target) {
        let value = Self.allows(text) ? text : nil
        guard entries[target] != value else { return }
        entries[target] = value
        dirty = true
        pending?.cancel()
        guard value != nil else {
            flush()
            return
        }
        pending = Task { [weak self, debounce] in
            do { try await Task.sleep(for: debounce) } catch { return }
            self?.flush()
        }
    }

    func discard() {
        pending?.cancel()
        pending = nil
        entries = [:]
        dirty = false
    }

    func flush() {
        pending?.cancel()
        pending = nil
        guard dirty else { return }
        do {
            if entries.isEmpty {
                try storage.removeDrafts(serverId: serverId)
            } else {
                let document = Document(server: serverFingerprint, entries: entries)
                try UserStorage.write(JSONEncoder().encode(document), to: storage.draftFile(serverId: serverId))
            }
            dirty = false
        } catch {
            onError()
        }
    }
}

extension ServerSession {
    public func draft(channelId: String, rootId: String) -> String {
        guard !myId.isEmpty else { return "" }
        return drafts?.text(for: .init(userId: myId, channelId: channelId, rootId: rootId)) ?? ""
    }

    public func updateDraft(_ text: String, channelId: String, rootId: String) {
        guard !myId.isEmpty, !channelId.isEmpty, connection == .connected || connection == .reconnecting else { return }
        drafts?.update(text, for: .init(userId: myId, channelId: channelId, rootId: rootId))
    }
}
