import Foundation
import Testing
@testable import BoltunKit

@Suite struct ImageDiskCacheTests {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let serverId = UUID()

    func client(_ cache: ImageDiskCache, user: String = "me", server: UUID? = nil) -> APIClient {
        var client = APIClient(baseURL: MockServer.baseURL.appending(path: "chat"), token: "test", transport: FakeTransport())
        client.imageAccount = (cache, server ?? serverId, user)
        return client
    }

    func response(_ url: URL, _ control: String = "private, max-age=300") -> HTTPURLResponse {
        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Cache-Control": control])!
    }

    @Test func onlyAuthenticatedAvatarAndEmojiEndpointsQualify() {
        var client = client(ImageDiskCache(directory: directory))
        let avatar = client.profileImageURL(userId: "u2", lastPictureUpdate: 345)
        #expect(client.imageCacheEntry(for: avatar) != nil)
        #expect(client.imageCacheEntry(for: client.profileImageURL(userId: "u2")) != nil)
        #expect(client.imageCacheEntry(for: client.customEmojiImageURL(id: "abc")) != nil)
        #expect(client.imageCacheEntry(for: client.fileURL(id: "abc")) == nil)
        #expect(client.imageCacheEntry(for: client.url("files/file/thumbnail")) == nil)
        #expect(client.imageCacheEntry(for: client.url("users/u2/image", query: ["other": "1"])) == nil)
        #expect(client.imageCacheEntry(for: URL(string: "https://other.example.com/chat/api/v4/users/u2/image")!) == nil)
        client.token = "replacement"
        #expect(client.imageCacheEntry(for: avatar) == nil)
    }

    @Test func restartReusesOnlyMatchingServerAccountAndRevision() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = client(ImageDiskCache(directory: directory))
        let url = first.profileImageURL(userId: "u2", lastPictureUpdate: 345)
        let entry = try #require(first.imageCacheEntry(for: url))
        let bytes = Data([1, 2, 3])
        await entry.store(bytes, response: response(url))
        let file = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        let cache = ImageDiskCache(directory: directory)
        let second = client(cache)
        #expect(await second.imageCacheEntry(for: url)?.read() == bytes)
        #expect(await client(cache, user: "other").imageCacheEntry(for: url)?.read() == nil)
        #expect(await client(cache, server: UUID()).imageCacheEntry(for: url)?.read() == nil)
        let changed = second.profileImageURL(userId: "u2", lastPictureUpdate: 346)
        #expect(await second.imageCacheEntry(for: changed)?.read() == nil)
    }

    @Test func limitEvictsLeastRecentlyUsedAndIgnoresOversizedImages() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let client = client(ImageDiskCache(directory: directory, capacity: 4))
        let urls = ["one", "two", "three"].map { client.customEmojiImageURL(id: $0) }
        let entries = try urls.map { url in try #require(client.imageCacheEntry(for: url)) }
        let bytes = Data([1, 2])
        await entries[0].store(bytes, response: response(urls[0]))
        await entries[1].store(bytes, response: response(urls[1]))
        #expect(await entries[0].read() == bytes)
        await entries[2].store(bytes, response: response(urls[2]))
        #expect(await entries[0].read() == bytes)
        #expect(await entries[1].read() == nil)
        #expect(await entries[2].read() == bytes)
        await entries[1].store(Data(repeating: 0, count: 5), response: response(urls[1]))
        #expect(await entries[1].read() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 2)
    }

    @Test func respectsCacheControlAndRemovesExpiredAndMissingFiles() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = client(ImageDiskCache(directory: directory))
        let url = first.customEmojiImageURL(id: "cat")
        let entry = try #require(first.imageCacheEntry(for: url))
        for control in ["private, no-store", "No-Cache", "max-age=0", "max-age = 0", "max-age=invalid"] {
            await entry.store(Data([1]), response: response(url, control))
            #expect(await entry.read() == nil)
        }
        let aged = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Age": "120", "Cache-Control": "max-age=60"])!
        await entry.store(Data([1]), response: aged)
        #expect(await entry.read() == nil)
        await entry.store(Data([1]), response: response(url))
        let manager = FileManager.default
        let file = try #require(manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        try manager.moveItem(at: file, to: file.deletingPathExtension().appendingPathExtension("1"))
        #expect(await entry.read() == nil)
        let restarted = client(ImageDiskCache(directory: directory))
        #expect(await restarted.imageCacheEntry(for: url)?.read() == nil)
        #expect(try manager.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @MainActor
    @Test(arguments: ["logout", "remove", "address", "unauthorized"])
    func accountCleanupBlocksLateWrites(action: String) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = MockServer()
        let storage = UserStorage(home: directory)
        let model = AppModel(store: storage, credentials: MemoryCredentialStore(), transport: server.transport, realtimeFactory: server.realtimeFactory())
        var config = model.addServer(name: "Chat", url: MockServer.baseURL)
        let session = model.makeSession(for: config, token: "test")
        defer { session.stop() }
        await session.start()
        let url = session.client.customEmojiImageURL(id: "cat")
        let entry = try #require(session.client.imageCacheEntry(for: url))
        let bytes = Data([1])
        await entry.store(bytes, response: response(url))
        #expect(await entry.read() == bytes)
        switch action {
        case "remove": await model.removeServer(config.id)
        case "address":
            config.url = URL(string: "https://other.example.com")!
            model.updateServer(config)
        case "unauthorized": session.handleUnauthorized()
        default: await model.logout(serverId: config.id)
        }
        #expect(await eventuallyAsync { await entry.read() == nil })
        await entry.store(bytes, response: response(url))
        #expect(await entry.read() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: storage.imageCacheDirectory.path).isEmpty)
    }
}
