import Darwin
import Foundation

public struct UserStorage: AppStateStoring {
    public let configuration: URL
    public let dataDirectory: URL
    let legacy: URL
    let imageCacheDirectory: URL
    var navigation: URL { dataDirectory.appending(path: "navigation.json") }

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        configuration = home.appending(path: ".config/boltun/config.json")
        dataDirectory = home.appending(path: ".local/share/boltun")
        imageCacheDirectory = home.appending(path: "Library/Caches/Boltun/Images")
        legacy = home.appending(path: "Library/Application Support/Boltun/state.json")
    }

    private struct Navigation: Codable {
        struct Selection: Codable {
            let team: String?
            let channels: [String: String]
        }

        var server: UUID?
        var selections: [String: Selection] = [:]

        init(_ state: AppState) {
            server = state.settings.lastServerId
            for item in state.servers {
                selections[item.id.uuidString] = Selection(team: item.lastTeamId, channels: item.lastChannelByTeam)
            }
        }

        func restore(into state: inout AppState) {
            state.settings.lastServerId = state.servers.first { $0.id == server }?.id
            for index in state.servers.indices {
                guard let selection = selections[state.servers[index].id.uuidString] else { continue }
                state.servers[index].lastTeamId = selection.team
                state.servers[index].lastChannelByTeam = selection.channels
            }
        }
    }

    public func load() -> AppState {
        guard FileManager.default.fileExists(atPath: configuration.path) else {
            guard let data = try? Data(contentsOf: legacy),
                  let state = try? JSONDecoder().decode(AppState.self, from: data) else { return AppState() }
            try? save(state, migrating: true)
            return state
        }
        var state = FileAppStateStore(fileURL: configuration).load()
        if let data = try? Data(contentsOf: navigation),
           let selection = try? JSONDecoder().decode(Navigation.self, from: data) {
            selection.restore(into: &state)
        }
        return state
    }

    public func save(_ state: AppState) throws {
        try save(state, migrating: false)
    }

    func saveNavigation(_ state: AppState) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try Self.write(encoder.encode(Navigation(state)), to: navigation)
    }

    private func save(_ state: AppState, migrating: Bool) throws {
        if FileManager.default.fileExists(atPath: configuration.path) {
            let previous = try Data(contentsOf: configuration)
            if (try? JSONDecoder().decode(AppState.self, from: previous)) == nil {
                let backup = configuration.deletingLastPathComponent().appending(path: "config-\(UUID().uuidString).invalid")
                try Self.write(previous, to: backup)
            }
        }
        var config = state
        config.settings.lastServerId = nil
        for index in config.servers.indices {
            config.servers[index].lastTeamId = nil
            config.servers[index].lastChannelByTeam = [:]
        }
        if migrating { try saveNavigation(state) }
        try FileAppStateStore(fileURL: configuration).save(config)
        if !migrating { try saveNavigation(state) }
    }

    public static func write(_ data: Data, to url: URL) throws {
        let manager = FileManager.default
        let directory = url.deletingLastPathComponent()
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let attributes = try? manager.attributesOfItem(atPath: url.path),
           attributes[.type] as? FileAttributeType == .typeRegular,
           attributes[.posixPermissions] as? Int == 0o600,
           (try? Data(contentsOf: url)) == data { return }
        var template = Array(directory.appending(path: ".boltun.XXXXXX").path.utf8CString)
        let descriptor = mkstemp(&template)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let temporary = URL(fileURLWithFileSystemRepresentation: template, isDirectory: false, relativeTo: nil)
        defer { try? manager.removeItem(at: temporary) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        guard rename(temporary.path, url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
