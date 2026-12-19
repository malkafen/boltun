import AppKit
import BoltunKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ImageStore {
    static let shared = ImageStore()

    private let cache = NSCache<NSString, NSImage>()
    private var inflight: [String: Task<DecodedImage?, Never>] = [:]
    private let failures = NSCache<NSString, NSDate>()
    var fetcher: @Sendable (URL, APIClient) async throws -> (Data, HTTPURLResponse?) = { url, client in
        try await client.dataWithResponse(at: url)
    }

    init(costLimit: Int = 96 << 20) {
        cache.totalCostLimit = costLimit
        cache.countLimit = 1500
        failures.countLimit = 1500
    }

    static func key(_ url: URL, client: APIClient?, maxPixel: CGFloat) -> String {
        let scope = client?.cacheID.uuidString ?? "none"
        return "\(scope)#\(Int(maxPixel))#\(url.absoluteString)"
    }

    static func authorizedClient(for url: URL, client: APIClient?) -> APIClient? {
        guard let client, client.ownsAPIURL(url) else { return nil }
        let parts = url.path(percentEncoded: true).dropFirst(client.apiBase.path(percentEncoded: true).count + 1).split(separator: "/")
        guard parts.count == 2 || parts.count == 3 else { return nil }
        switch parts[0] {
        case "files":
            guard parts.count == 2 || parts[2] == "preview" || parts[2] == "thumbnail" else { return nil }
        case "users", "teams", "emoji":
            guard parts.count == 3, parts[2] == "image" else { return nil }
        default: return nil
        }
        return client
    }

    func cached(_ url: URL, client: APIClient?, maxPixel: CGFloat) -> NSImage? {
        cache.object(forKey: Self.key(url, client: client, maxPixel: maxPixel) as NSString)
    }

    func insert(_ image: NSImage, for url: URL, client: APIClient?, maxPixel: CGFloat) {
        let cost = Int(image.size.width * image.size.height * 4)
        cache.setObject(image, forKey: Self.key(url, client: client, maxPixel: maxPixel) as NSString, cost: cost)
    }

    func image(for url: URL, client: APIClient?, maxPixel: CGFloat) async -> NSImage? {
        guard let authorized = Self.authorizedClient(for: url, client: client) else { return nil }
        let key = Self.key(url, client: client, maxPixel: maxPixel)
        if let hit = cache.object(forKey: key as NSString) { return hit }
        if let failedAt = failures.object(forKey: key as NSString), -failedAt.timeIntervalSinceNow < 60 { return nil }
        if let running = inflight[key] {
            guard let decoded = await running.value else { return nil }
            return cache.object(forKey: key as NSString) ?? decoded.makeImage()
        }
        let fetch = fetcher
        let task = Task.detached(priority: .utility) { () -> DecodedImage? in
            let entry = authorized.imageCacheEntry(for: url)
            if let data = await entry?.read(), let decoded = ImageDecoder.decode(data, maxPixel: maxPixel) {
                return decoded
            }
            guard let (data, response) = try? await fetch(url, authorized),
                  let decoded = ImageDecoder.decode(data, maxPixel: maxPixel) else { return nil }
            if let entry, let response, response.url == url { await entry.store(data, response: response) }
            return decoded
        }
        inflight[key] = task
        let image = await task.value?.makeImage()
        inflight[key] = nil
        if let image {
            insert(image, for: url, client: client, maxPixel: maxPixel)
        } else {
            failures.setObject(NSDate(), forKey: key as NSString)
        }
        return image
    }

    func removeAll() {
        cache.removeAllObjects()
        failures.removeAllObjects()
    }
}

struct DecodedImage: @unchecked Sendable {
    let image: CGImage

    @MainActor func makeImage() -> NSImage {
        NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}

enum ImageDecoder {
    static func decode(_ data: Data, maxPixel: CGFloat) -> DecodedImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixel),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return DecodedImage(image: image)
    }

    static func properties(_ data: Data) -> ImageSourceProperties? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let values = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return nil }
        let width = (values[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let height = (values[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        let orientation = (values[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let rotated = (5...8).contains(orientation)
        return ImageSourceProperties(
            pixelSize: rotated ? CGSize(width: height, height: width) : CGSize(width: width, height: height),
            frameCount: CGImageSourceGetCount(source),
            type: CGImageSourceGetType(source).map { $0 as String }
        )
    }
}

struct ImageSourceProperties: Equatable, Sendable {
    let pixelSize: CGSize
    let frameCount: Int
    let type: String?

    var isAnimatedGIF: Bool { frameCount > 1 && type == UTType.gif.identifier }
}

struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    let client: APIClient?
    var maxPixel: CGFloat = 256
    var contentMode: ContentMode = .fill
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var loaded: (key: String, image: NSImage)?

    var body: some View {
        let key = url.map { ImageStore.key($0, client: client, maxPixel: maxPixel) }
        let image = loaded?.key == key ? loaded?.image : url.flatMap { ImageStore.shared.cached($0, client: client, maxPixel: maxPixel) }
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: contentMode)
            } else {
                placeholder()
            }
        }
        .task(id: key) {
            guard let url, let key else {
                loaded = nil
                return
            }
            guard let image = await ImageStore.shared.image(for: url, client: client, maxPixel: maxPixel), !Task.isCancelled else { return }
            loaded = (key, image)
        }
    }
}
