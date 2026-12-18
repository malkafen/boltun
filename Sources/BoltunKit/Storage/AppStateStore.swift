import Foundation

public protocol AppStateStoring: Sendable {
    func load() -> AppState
    func save(_ state: AppState) throws
}

public struct FileAppStateStore: AppStateStoring {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() -> AppState {
        guard let data = try? Data(contentsOf: fileURL),
              let state = try? JSONDecoder().decode(AppState.self, from: data)
        else { return AppState() }
        return state
    }

    public func save(_ state: AppState) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try UserStorage.write(encoder.encode(state), to: fileURL)
    }
}

public final class MemoryAppStateStore: AppStateStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var state: AppState

    public init(_ state: AppState = AppState()) {
        self.state = state
    }

    public func load() -> AppState {
        lock.withLock { state }
    }

    public func save(_ state: AppState) throws {
        lock.withLock { self.state = state }
    }
}
