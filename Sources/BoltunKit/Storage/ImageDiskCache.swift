import CryptoKit
import Foundation

package actor ImageDiskCache {
    package struct Entry: Sendable {
        let cache: ImageDiskCache
        let session: UUID
        let name: String

        package func read() async -> Data? {
            await cache.read(self)
        }

        package func store(_ data: Data, response: HTTPURLResponse) async {
            await cache.store(data, for: self, response: response)
        }
    }

    private struct File {
        let url: URL
        let size: Int
        let expires: Date
        var lastUsed: Date
    }

    private let directory: URL
    private let capacity: Int
    private let fileLimit = 5000
    private let maximumFileSize = 2 << 20
    private var files: [String: File] = [:]
    private var total = 0
    private var indexed = false
    private var revoked = Set<UUID>()

    init(directory: URL, capacity: Int = 100 << 20) {
        self.directory = directory
        self.capacity = capacity
    }

    private func indexIfNeeded() {
        guard !indexed else { return }
        indexed = true
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        let now = Date()
        for url in urls {
            let name = url.deletingPathExtension().lastPathComponent
            guard name.utf8.count == 101, UUID(uuidString: String(name.prefix(36))) != nil,
                  let expiry = TimeInterval(url.pathExtension),
                  let attributes = try? url.resourceValues(forKeys: keys),
                  attributes.isRegularFile == true, attributes.isSymbolicLink == false,
                  let size = attributes.fileSize, let date = attributes.contentModificationDate else { continue }
            let expires = Date(timeIntervalSince1970: expiry)
            guard expires > now, size <= min(capacity, maximumFileSize), files[name] == nil else {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            files[name] = File(url: url, size: size, expires: expires, lastUsed: date)
            total += size
        }
        trim()
    }

    private func remove(_ name: String) {
        guard let file = files.removeValue(forKey: name) else { return }
        total -= file.size
        try? FileManager.default.removeItem(at: file.url)
    }

    private func trim() {
        guard total > capacity || files.count > fileLimit else { return }
        let targetBytes = capacity - capacity / 10
        let targetCount = fileLimit - fileLimit / 10
        for (name, _) in files.sorted(by: { $0.value.lastUsed < $1.value.lastUsed }) {
            if total <= targetBytes && files.count <= targetCount { break }
            remove(name)
        }
    }

    func clear(serverId: UUID, session: UUID?) {
        if let session { revoked.insert(session) }
        indexIfNeeded()
        for name in files.keys where name.hasPrefix(serverId.uuidString + "-") { remove(name) }
    }

    private func read(_ entry: Entry) -> Data? {
        guard !revoked.contains(entry.session) else { return nil }
        indexIfNeeded()
        guard let file = files[entry.name] else { return nil }
        guard file.expires > Date(), let data = try? Data(contentsOf: file.url), data.count == file.size else {
            remove(entry.name)
            return nil
        }
        files[entry.name]?.lastUsed = Date()
        return data
    }

    private func store(_ data: Data, for entry: Entry, response: HTTPURLResponse) {
        guard !revoked.contains(entry.session), response.statusCode == 200,
              !data.isEmpty, data.count <= min(capacity, maximumFileSize) else { return }
        indexIfNeeded()
        remove(entry.name)
        guard let lifetime = Self.lifetime(response) else { return }
        let now = Date()
        let expiry = Int(now.timeIntervalSince1970 + lifetime)
        let url = directory.appending(path: entry.name).appendingPathExtension(String(expiry))
        do {
            try UserStorage.write(data, to: url)
        } catch {
            return
        }
        files[entry.name] = File(url: url, size: data.count, expires: Date(timeIntervalSince1970: TimeInterval(expiry)), lastUsed: now)
        total += data.count
        trim()
    }

    private static func lifetime(_ response: HTTPURLResponse) -> TimeInterval? {
        let control = response.value(forHTTPHeaderField: "Cache-Control")?.lowercased() ?? ""
        var lifetime: TimeInterval = 86400
        for part in control.split(separator: ",") {
            let directive = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if directive.first == "no-store" || directive.first == "no-cache" { return nil }
            if directive.first == "max-age" {
                guard directive.count == 2, let seconds = Int(directive[1]), seconds > 0 else { return nil }
                lifetime = min(lifetime, TimeInterval(seconds))
            }
        }
        let age = response.value(forHTTPHeaderField: "Age").flatMap(Int.init) ?? 0
        lifetime -= TimeInterval(max(0, age))
        return lifetime > 0 ? lifetime : nil
    }
}

extension APIClient {
    package func imageCacheEntry(for url: URL) -> ImageDiskCache.Entry? {
        guard let imageAccount, token?.isEmpty == false, !imageAccount.userId.isEmpty else { return nil }
        let id = url.deletingLastPathComponent().lastPathComponent
        guard !id.isEmpty else { return nil }
        let revision = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value.flatMap(Int64.init) ?? 0
        guard url == profileImageURL(userId: id, lastPictureUpdate: revision) || url == customEmojiImageURL(id: id) else { return nil }
        let identity = imageAccount.userId + "\n" + url.absoluteString
        let digest = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return ImageDiskCache.Entry(cache: imageAccount.cache, session: cacheID, name: imageAccount.serverId.uuidString + "-" + digest)
    }
}
