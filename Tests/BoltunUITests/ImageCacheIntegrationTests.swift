import AppKit
import Testing
@testable import BoltunKit
@testable import BoltunUI

@Suite @MainActor struct ImageCacheIntegrationTests {
    @Test func freshStoreReusesBytesForDifferentSizesAndRepairsCorruption() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        var client = APIClient(baseURL: Fixture.serverURL, token: "test")
        client.imageAccount = (ImageDiskCache(directory: directory), UUID(), "me")
        let avatar = client.profileImageURL(userId: "alice", lastPictureUpdate: 123)
        let count = Counter()
        let bytes = TestImages.png(seed: "avatar", size: 64)
        let first = ImageStore()
        first.fetcher = { url, _ in
            count.increment()
            return (bytes, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        }
        #expect(await first.image(for: avatar, client: client, maxPixel: 16)?.size.width == 16)
        let second = ImageStore()
        second.fetcher = first.fetcher
        #expect(await second.image(for: avatar, client: client, maxPixel: 32)?.size.width == 32)
        #expect(count.value == 1)
        let file = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        try Data(repeating: 0, count: bytes.count).write(to: file)
        second.removeAll()
        #expect(await second.image(for: avatar, client: client, maxPixel: 32) != nil)
        #expect(count.value == 2)
        #expect(await client.imageCacheEntry(for: avatar)?.read() == bytes)
    }
}
