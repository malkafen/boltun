import Foundation
import Network

@MainActor
public final class AgentHTTPServer {
    public typealias Handler = @MainActor @Sendable (String, String, Data) async -> (Int, Data)
    private var startup: CheckedContinuation<UInt16, Error>?
    private var deadline: Task<Void, Never>?
    public var onFailure: (() -> Void)?
    private var listener: NWListener?
    private var connections: [UUID: NWConnection] = [:]
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private let queue = DispatchQueue(label: "boltun.agent.http")

    public init() {}

    public static func validAddress(_ address: String) -> Bool {
        let parts = address.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let values = parts.compactMap { part -> UInt8? in
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  part == "0" || part.first != "0" else { return nil }
            return UInt8(part)
        }
        return values.count == 4 && values[0] != 0 && values[0] < 224
    }

    public func start(address: String, port: UInt16, token: String, handler: @escaping Handler) async throws -> UInt16 {
        guard Self.validAddress(address), !token.isEmpty, listener == nil else { throw ServerError.invalidAddress }
        let parameters = NWParameters.tcp
        if address.hasPrefix("127.") { parameters.requiredInterfaceType = .loopback }
        parameters.requiredLocalEndpoint = .hostPort(host: .init(address), port: .init(rawValue: port)!)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self, weak listener] connection in
            Task { @MainActor in
                guard let self, let listener, self.listener === listener else { connection.cancel(); return }
                self.accept(connection, address: address, token: token, handler: handler)
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            startup = continuation
            deadline = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { self?.stop() }
            }
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                Task { @MainActor in
                    guard let self, let listener, self.listener === listener else { return }
                    switch state {
                    case .ready:
                        guard let port = listener.port else { self.stop(); return }
                        self.deadline?.cancel()
                        self.startup?.resume(returning: port.rawValue)
                        self.startup = nil
                    case .failed, .cancelled:
                        let running = self.startup == nil
                        self.stop()
                        if running { self.onFailure?() }
                    default: break
                    }
                }
            }
            listener.start(queue: queue)
        }
    }

    public func stop() {
        deadline?.cancel()
        startup?.resume(throwing: ServerError.unavailable)
        startup = nil
        listener?.cancel()
        listener = nil
        for task in tasks.values { task.cancel() }
        for connection in connections.values { connection.cancel() }
        tasks.removeAll()
        connections.removeAll()
    }

    private func accept(_ connection: NWConnection, address: String, token: String, handler: @escaping Handler) {
        guard connections.count < 32, let port = listener?.port?.rawValue else { connection.cancel(); return }
        let id = UUID()
        connections[id] = connection
        connection.start(queue: queue)
        tasks[id] = Task { [weak self] in
            let timeout = Task {
                try? await Task.sleep(for: .seconds(10))
                if !Task.isCancelled { connection.cancel() }
            }
            defer {
                timeout.cancel()
                connection.cancel()
                self?.connections[id] = nil
                self?.tasks[id] = nil
            }
            let request = try? await Self.readRequest(connection)
            timeout.cancel()
            guard !Task.isCancelled else { return }
            let result: (Int, Data)
            if let request {
                if let status = request.rejection(address: address, port: port, token: token) {
                    result = (status, Data())
                } else {
                    result = await handler(request.method, request.path, request.body)
                }
            } else {
                result = (400, Data())
            }
            guard !Task.isCancelled else { return }
            let writeTimeout = Task {
                try? await Task.sleep(for: .seconds(10))
                if !Task.isCancelled { connection.cancel() }
            }
            defer { writeTimeout.cancel() }
            let response = Self.response(status: result.0, data: result.1, instructions: request?.path == "/instructions")
            await withCheckedContinuation { continuation in
                connection.send(content: response, completion: .contentProcessed { _ in continuation.resume() })
            }
        }
    }

    private static func response(status: Int, data: Data, instructions: Bool) -> Data {
        let body = status == 202 ? Data() : data
        let type = instructions ? "text/plain; charset=utf-8" : "application/json"
        var headers = [
            "HTTP/1.1 \(status) Response", "Content-Type: \(type)", "Content-Length: \(body.count)",
            "Cache-Control: no-store", "Connection: close", "X-Content-Type-Options: nosniff"
        ]
        if status == 405 { headers.append("Allow: POST") }
        if status == 401 { headers.append("WWW-Authenticate: Bearer") }
        return Data((headers.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body
    }

    private struct Request {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data

        func rejection(address: String, port: UInt16, token: String) -> Int? {
            let host = headers["host"]
            guard headers["origin"] == nil,
                  host == "\(address):\(port)" || (address == "127.0.0.1" && host == "localhost:\(port)") else { return 400 }
            if let version = headers["mcp-protocol-version"], !AgentReader.versions.contains(version) { return 400 }
            if method == "GET" && path == "/instructions" { return nil }
            guard headers["authorization"] == "Bearer \(token)" else { return 401 }
            return method == "POST" ? nil : 405
        }
    }

    private enum ServerError: Error { case invalidAddress, malformed, unavailable }

    nonisolated private static func readRequest(_ connection: NWConnection) async throws -> Request {
        var data = Data()
        var headerEnd: Data.Index?
        while headerEnd == nil {
            let chunk = try await receive(connection)
            guard !chunk.isEmpty else { throw ServerError.malformed }
            data.append(chunk)
            headerEnd = data.range(of: Data("\r\n\r\n".utf8))?.upperBound
            guard (headerEnd ?? data.endIndex) <= 16384 else { throw ServerError.malformed }
        }
        guard let end = headerEnd, let text = String(data: data[..<(end - 4)], encoding: .utf8) else { throw ServerError.malformed }
        let lines = text.components(separatedBy: "\r\n")
        guard lines.allSatisfy({ !$0.contains("\r") && !$0.contains("\n") }) else { throw ServerError.malformed }
        let first = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard first.count == 3, first[2] == "HTTP/1.1", !first[0].isEmpty, first[1].first == "/" else { throw ServerError.malformed }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { throw ServerError.malformed }
            let name = String(line[..<colon]).lowercased()
            guard !name.isEmpty, name.utf8.allSatisfy({ (33...126).contains($0) && $0 != 58 }), headers[name] == nil else { throw ServerError.malformed }
            headers[name] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        guard headers["transfer-encoding"] == nil else { throw ServerError.malformed }
        let length: Int
        if let value = headers["content-length"] {
            guard !value.isEmpty, value.allSatisfy({ $0.isASCII && $0.isNumber }), let parsed = Int(value), parsed <= 65_536 else { throw ServerError.malformed }
            length = parsed
        } else { length = 0 }
        while data.count - end < length {
            let chunk = try await receive(connection)
            guard !chunk.isEmpty else { throw ServerError.malformed }
            data.append(chunk)
        }
        guard data.count - end == length else { throw ServerError.malformed }
        return Request(method: String(first[0]), path: String(first[1]), headers: headers, body: Data(data[end...]))
    }

    nonisolated private static func receive(_ connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: data ?? Data()) }
            }
        }
    }
}
