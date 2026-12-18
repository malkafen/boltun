import AppKit
import Darwin
import Foundation

enum InstallError: String, Error {
    case invalidSource = "Invalid Boltun app."
    case unexpectedDestination = "The destination is not a Boltun app."
    case running = "Quit Boltun before installing."
}

struct FileIdentity: Equatable {
    let device: dev_t
    let inode: ino_t

    init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
    }
}

struct DestinationChanged: LocalizedError {
    let path: String
    var errorDescription: String? { "Destination changed during installation. Previous item preserved at \(path)." }
}

func validSignature(_ url: URL) throws -> Bool {
    let check = Process()
    check.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    check.arguments = ["--verify", "--strict", "--deep", url.path]
    try check.run()
    check.waitUntilExit()
    return check.terminationReason == .exit && check.terminationStatus == 0
}

func isBoltun(_ url: URL) -> Bool {
    guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
          values.isDirectory == true, values.isSymbolicLink == false,
          let bundle = Bundle(url: url), bundle.bundleIdentifier == "io.github.malkafen.boltun",
          let executable = bundle.executableURL, executable.lastPathComponent == "Boltun" else { return false }
    return FileManager.default.isExecutableFile(atPath: executable.path)
}

func install(_ source: URL, into directory: URL) throws {
    guard isBoltun(source) else { throw InstallError.invalidSource }
    let manager = FileManager.default
    let destination = directory.appending(path: "Boltun.app")
    let staging = directory.appending(path: ".boltun-install-\(UUID().uuidString)")
    try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    var preserve = false
    defer { if !preserve { try? manager.removeItem(at: staging) } }
    let copy = staging.appending(path: "Boltun.app")
    try manager.copyItem(at: source, to: copy)
    guard isBoltun(copy), try validSignature(copy) else { throw InstallError.invalidSource }
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: "io.github.malkafen.boltun")
    if running.contains(where: { $0.bundleURL?.resolvingSymlinksInPath().path == destination.resolvingSymlinksInPath().path }) {
        throw InstallError.running
    }
    let flags: UInt32
    let previous = FileIdentity(destination)
    if previous != nil {
        guard isBoltun(destination), try validSignature(destination) else {
            throw InstallError.unexpectedDestination
        }
        flags = UInt32(RENAME_SWAP)
    } else {
        flags = UInt32(RENAME_EXCL)
    }
    guard renamex_np(copy.path, destination.path, flags) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    if let previous, previous != FileIdentity(copy) {
        preserve = true
        throw DestinationChanged(path: copy.path)
    }
}

do {
    guard CommandLine.arguments.count == 3 else { throw InstallError.invalidSource }
    let source = URL(fileURLWithPath: CommandLine.arguments[1])
    let directory = URL(fileURLWithPath: CommandLine.arguments[2])
    try install(source, into: directory)
} catch {
    let message = (error as? InstallError)?.rawValue ?? error.localizedDescription
    FileHandle.standardError.write(Data("Boltun: \(message)\n".utf8))
    exit(1)
}
