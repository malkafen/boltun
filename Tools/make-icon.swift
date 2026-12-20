import AppKit
import Foundation

let outputDirectory = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"
let entries: [(name: String, pixels: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]

let artworkURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("AppIcon.png")
let artworkData = try Data(contentsOf: artworkURL)
guard let artwork = NSBitmapImageRep(data: artworkData)?.cgImage else {
    FileHandle.standardError.write(Data("Cannot read AppIcon.png. Replace it with a valid PNG.\n".utf8))
    exit(1)
}

func render(_ image: CGImage, pixels: Int) -> Data? {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
    let context = graphics.cgContext
    let bounds = CGRect(x: 0, y: 0, width: pixels, height: pixels)
    context.clear(bounds)
    context.interpolationQuality = .high
    context.draw(image, in: bounds)
    graphics.flushGraphics()
    return rep.representation(using: .png, properties: [:])
}

let directory = URL(fileURLWithPath: outputDirectory)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
for entry in entries {
    guard let data = render(artwork, pixels: entry.pixels) else {
        FileHandle.standardError.write(Data("failed to render \(entry.name)\n".utf8))
        exit(1)
    }
    try data.write(to: directory.appending(path: "\(entry.name).png"))
}
print("Wrote \(entries.count) images to \(directory.path)")
