import Foundation
import Testing
@testable import BoltunKit

@MainActor @Suite struct TextDraftsTests {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    var storage: UserStorage { UserStorage(home: home) }
    let server = ServerConfig(name: "Test", url: MockServer.baseURL)
    var file: URL { storage.draftFile(serverId: server.id) }
    let target = TextDrafts.Target(userId: "one", channelId: "town", rootId: "")

    private func drafts() throws -> TextDrafts {
        try TextDrafts(storage: storage, server: server) { Issue.record("Draft write failed") }
    }

    @Test func writesOnlyChangedTextAfterDebounceAndRemovesEmptyFiles() async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let store = try drafts()
        store.debounce = .milliseconds(50)
        store.update("", for: target)
        store.flush()
        #expect(!FileManager.default.fileExists(atPath: home.path))
        store.update("earlier", for: target)
        store.update(" latest\ntext 👋 ", for: target)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(await eventually { FileManager.default.fileExists(atPath: file.path) })
        #expect(try drafts().text(for: target) == " latest\ntext 👋 ")
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        store.update("  ", for: target)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func keysCannotCollideOrBecomePaths() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let store = try drafts()
        let targets = [
            target,
            TextDrafts.Target(userId: "two", channelId: "town", rootId: ""),
            TextDrafts.Target(userId: "one", channelId: "town", rootId: "reply"),
            TextDrafts.Target(userId: "one", channelId: "town:reply", rootId: ""),
            TextDrafts.Target(userId: "../other", channelId: "town", rootId: "../../other"),
        ]
        for (index, key) in targets.enumerated() { store.update("text \(index)", for: key) }
        store.flush()
        let restored = try drafts()
        for (index, key) in targets.enumerated() { #expect(restored.text(for: key) == "text \(index)") }
        let other = try TextDrafts(storage: storage, server: ServerConfig(name: "Other", url: server.url)) {}
        var changedURL = server
        changedURL.url = URL(string: "https://other.example.com")!
        let edited = try TextDrafts(storage: storage, server: changedURL) {}
        #expect(edited.text(for: target).isEmpty)
        #expect(other.text(for: target).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: storage.dataDirectory.path) == [file.lastPathComponent])
    }

    @Test func excludesCommandsAndCredentialAssignments() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let store = try drafts()
        for value in [" /echo sample", "\n/help", "password: sample", #"{"password":"sample"}"#, "Authorization: Bearer sample",
                      "TOKEN=sample", "api_key: sample", "https://user:sample@example.com", "-----BEGIN PRIVATE KEY-----"] {
            store.update(value, for: target)
            store.flush()
            #expect(store.text(for: target).isEmpty)
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
        #expect(TextDrafts.allows("Check the password reset page at https://example.com"))
    }

    @Test func corruptDraftsAreLeftIntact() throws {
        defer { try? FileManager.default.removeItem(at: home) }
        let data = Data("bad".utf8)
        try UserStorage.write(data, to: file)
        #expect(throws: DecodingError.self) { try drafts() }
        #expect(try Data(contentsOf: file) == data)
    }

    @Test(arguments: ["logout", "remove", "url"])
    func accountRemovalCancelsPendingWrites(_ action: String) async throws {
        defer { try? FileManager.default.removeItem(at: home) }
        try storage.save(AppState(servers: [server]))
        let app = AppModel(store: storage, credentials: MemoryCredentialStore(), transport: FakeTransport())
        let session = app.makeSession(for: server)
        session.me = User(id: "one", username: "user")
        session.connection = .connected
        session.updateDraft("sentinel", channelId: "town", rootId: "")
        app.appDidResignActive()
        #expect(FileManager.default.fileExists(atPath: file.path))
        session.drafts?.debounce = .milliseconds(20)
        session.updateDraft("pending", channelId: "town", rootId: "")
        switch action {
        case "logout": await app.logout(serverId: server.id)
        case "remove": await app.removeServer(server.id)
        default:
            var edited = server
            edited.url = URL(string: "https://other.example.com")!
            app.updateServer(edited)
        }
        session.updateDraft("late", channelId: "town", rootId: "")
        try await Task.sleep(for: .milliseconds(60))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(session.draft(channelId: "town", rootId: "").isEmpty)
    }
}
