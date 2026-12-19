import Foundation
import Testing
@testable import BoltunKit

@MainActor
@Suite struct NavigationStorageTests {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func rapidNavigationOnlyWritesTheLastSelection() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let store = UserStorage(home: home)
        let model = AppModel(store: store, credentials: MemoryCredentialStore())
        let server = model.addServer(name: "Work", url: MockServer.baseURL)
        model.navigationDelay = .milliseconds(50)
        let other = model.addServer(name: "Other", url: URL(string: "https://two.example.com")!)
        await model.select(serverId: other.id)
        for channel in ["one", "two", "three"] {
            model.rememberSelection(serverId: server.id, teamId: "team", channelId: channel)
        }
        #expect(model.servers.first?.lastChannelByTeam["team"] == "three")
        #expect(store.load().servers.first?.lastTeamId == nil)
        #expect(store.load().settings.lastServerId == nil)
        #expect(await eventually { store.load().servers.first?.lastChannelByTeam["team"] == "three" })
        #expect(store.load().settings.lastServerId == other.id)
    }

    @Test func lifecycleAndSettingsFlushPendingSelection() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let store = UserStorage(home: home)
        let model = AppModel(store: store, credentials: MemoryCredentialStore())
        let server = model.addServer(name: "Work", url: MockServer.baseURL)
        model.navigationDelay = .seconds(30)
        model.rememberSelection(serverId: server.id, teamId: "team", channelId: "one")
        model.appDidResignActive()
        #expect(store.load().servers.first?.lastChannelByTeam["team"] == "one")
        model.rememberSelection(serverId: server.id, teamId: "team", channelId: "two")
        model.settings.fontScale = 1.2
        #expect(store.load().servers.first?.lastChannelByTeam["team"] == "two")
        model.rememberSelection(serverId: server.id, teamId: "team", channelId: "three")
        model.stopAll()
        #expect(store.load().servers.first?.lastChannelByTeam["team"] == "three")
    }
}
