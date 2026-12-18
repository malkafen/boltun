import Foundation
import Testing
@testable import BoltunKit

@Suite struct UserStorageTests {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    var store: UserStorage { UserStorage(home: home) }
    let manager = FileManager.default

    func sample() -> AppState {
        let server = ServerConfig(
            name: "Work", url: URL(string: "https://chat.example.com")!,
            lastTeamId: "team-a", lastChannelByTeam: ["team-a": "private-channel"],
            teamLayout: TeamLayout(favorites: ["team-b"])
        )
        var settings = AppSettings()
        settings.lastServerId = server.id
        settings.fontScale = 1.2
        return AppState(servers: [server], settings: settings)
    }

    @Test func cleanLaunchDoesNotWrite() {
        #expect(store.load() == AppState())
        #expect(!manager.fileExists(atPath: home.path))
    }

    @Test func separatePrivateFilesRoundTrip() throws {
        defer { try? manager.removeItem(at: home) }
        let state = sample()
        try store.save(state)
        #expect(store.load() == state)
        #expect(store.configuration.path == home.appending(path: ".config/boltun/config.json").path)
        #expect(store.navigation.path == home.appending(path: ".local/share/boltun/navigation.json").path)
        let config = try String(contentsOf: store.configuration, encoding: .utf8)
        let navigation = try String(contentsOf: store.navigation, encoding: .utf8)
        #expect(!config.contains("private-channel"))
        #expect(!navigation.contains("chat.example.com"))
        #expect(!navigation.contains("fontScale"))
        for file in [store.configuration, store.navigation] {
            let parent = file.deletingLastPathComponent()
            #expect(try manager.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
            #expect(try manager.attributesOfItem(atPath: parent.path)[.posixPermissions] as? Int == 0o700)
            #expect(try manager.contentsOfDirectory(atPath: parent.path) == [file.lastPathComponent])
        }
    }

    @Test func importsOnceWithoutRemovingOriginal() throws {
        defer { try? manager.removeItem(at: home) }
        let state = sample()
        let old = FileAppStateStore(fileURL: store.legacy)
        try old.save(state)
        #expect(store.load() == state)
        #expect(manager.fileExists(atPath: store.configuration.path))
        try store.save(AppState())
        #expect(store.load() == AppState())
        #expect(old.load() == state)
    }

    @Test func interruptedImportCanRetry() throws {
        defer { try? manager.removeItem(at: home) }
        let state = sample()
        try FileAppStateStore(fileURL: store.legacy).save(state)
        try manager.createDirectory(at: store.navigation, withIntermediateDirectories: true)
        #expect(store.load() == state)
        #expect(!manager.fileExists(atPath: store.configuration.path))
        try manager.removeItem(at: store.navigation)
        #expect(store.load() == state)
        #expect(manager.fileExists(atPath: store.navigation.path))
    }

    @Test func corruptConfigurationIsPreservedBeforeReplacement() throws {
        defer { try? manager.removeItem(at: home) }
        let bytes = Data("{invalid".utf8)
        try UserStorage.write(bytes, to: store.configuration)
        #expect(store.load() == AppState())
        let state = sample()
        try store.save(state)
        let directory = store.configuration.deletingLastPathComponent()
        let files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let backup = try #require(files.first { $0.pathExtension == "invalid" })
        #expect(try Data(contentsOf: backup) == bytes)
        #expect(store.load() == state)
    }

    @Test func corruptNavigationCannotEraseServersOrPreferences() throws {
        defer { try? manager.removeItem(at: home) }
        let state = sample()
        try store.save(state)
        try Data("bad".utf8).write(to: store.navigation)
        let loaded = store.load()
        #expect(loaded.servers.first?.id == state.servers.first?.id)
        #expect(loaded.servers.first?.lastTeamId == nil)
        #expect(loaded.settings.fontScale == 1.2)
    }

    @Test func navigationCannotReintroduceRemovedServers() throws {
        defer { try? manager.removeItem(at: home) }
        try store.save(sample())
        try FileAppStateStore(fileURL: store.configuration).save(AppState())
        #expect(store.load() == AppState())
    }
}
