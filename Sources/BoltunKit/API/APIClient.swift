import Foundation

public enum HTTPMethod: String, Sendable {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case delete = "DELETE"
}

public struct APIClient: Sendable {
    public let baseURL: URL
    public private(set) var cacheID = UUID()
    var imageAccount: (cache: ImageDiskCache, serverId: UUID, userId: String)?
    public var token: String? {
        didSet {
            if token != oldValue {
                cacheID = UUID()
                imageAccount = nil
            }
        }
    }
    public let transport: HTTPTransport

    public init(baseURL: URL, token: String? = nil, transport: HTTPTransport? = nil) {
        self.baseURL = baseURL
        self.token = token
        self.transport = transport ?? URLSessionTransport()
    }

    public static func normalize(_ raw: String) throws -> URL {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw APIError.invalidURL(raw) }
        if !value.contains("://") { value = "https://" + value }
        while value.hasSuffix("/") { value.removeLast() }
        guard let components = URLComponents(string: value),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              let url = components.url, Self.hasSafePath(url)
        else { throw APIError.invalidURL(raw) }
        return url
    }

    public var apiBase: URL { baseURL.appending(path: "api/v4") }

    package static func hasSafePath(_ url: URL) -> Bool {
        let path = url.path(percentEncoded: true).lowercased()
        guard !path.contains("%2f"), !path.contains("%5c"), !path.contains("%25"),
              !path.contains("\\"), !path.contains("//") else { return false }
        return !url.path(percentEncoded: false).split(separator: "/").contains { $0 == "." || $0 == ".." }
    }

    package func ownsAPIURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == baseURL.scheme?.lowercased(),
              let host = url.host(), host.lowercased() == baseURL.host()?.lowercased(),
              url.port == baseURL.port, url.user == nil, url.password == nil,
              Self.hasSafePath(url) else { return false }
        return url.path(percentEncoded: true).hasPrefix(apiBase.path(percentEncoded: true) + "/")
    }

    public func url(_ path: String, query: [String: String] = [:]) -> URL {
        var components = URLComponents(url: apiBase.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            components.percentEncodedQuery = query
                .sorted { $0.key < $1.key }
                .map { "\(Self.encodeQueryComponent($0.key))=\(Self.encodeQueryComponent($0.value))" }
                .joined(separator: "&")
        }
        return components.url!
    }

    static let queryAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: Unicode.Scalar(0)..<Unicode.Scalar(128)))
        set.insert(charactersIn: "-._~")
        return set
    }()

    static func encodeQueryComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? value
    }

    public func request(_ method: HTTPMethod, _ path: String, query: [String: String] = [:], body: Data? = nil, contentType: String = "application/json") -> URLRequest {
        var request = URLRequest(url: url(path, query: query))
        request.httpMethod = method.rawValue
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = body
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    @discardableResult
    public func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, ownsAPIURL(url) else { throw APIError.invalidResponse }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch {
            if APIError.isCancellation(error) { throw CancellationError() }
            throw APIError.wrap(error)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw APIError.from(status: response.statusCode, data: data)
        }
        return (data, response)
    }

    public func send<T: Decodable>(_ type: T.Type, _ method: HTTPMethod, _ path: String, query: [String: String] = [:]) async throws -> T {
        try await decode(T.self, request(method, path, query: query))
    }

    public func send<T: Decodable, B: Encodable>(_ type: T.Type, _ method: HTTPMethod, _ path: String, query: [String: String] = [:], json: B) async throws -> T {
        try await decode(T.self, request(method, path, query: query, body: encode(json)))
    }

    public func sendVoid(_ method: HTTPMethod, _ path: String, query: [String: String] = [:]) async throws {
        try await perform(request(method, path, query: query))
    }

    public func sendVoid<B: Encodable>(_ method: HTTPMethod, _ path: String, query: [String: String] = [:], json: B) async throws {
        try await perform(request(method, path, query: query, body: encode(json)))
    }

    func encode<B: Encodable>(_ value: B) throws -> Data {
        do {
            return try MattermostJSON.encoder.encode(value)
        } catch {
            throw APIError.wrap(error)
        }
    }

    func decode<T: Decodable>(_ type: T.Type, _ request: URLRequest) async throws -> T {
        let (data, _) = try await perform(request)
        do {
            return try MattermostJSON.decoder.decode(T.self, from: data)
        } catch {
            throw APIError.wrap(error)
        }
    }

    public func data(at url: URL) async throws -> Data {
        try await dataWithResponse(at: url).0
    }

    package func dataWithResponse(at url: URL) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return try await perform(request)
    }

    public var webSocketURL: URL {
        var components = URLComponents(url: apiBase.appending(path: "websocket"), resolvingAgainstBaseURL: false)!
        components.scheme = components.scheme?.lowercased() == "http" ? "ws" : "wss"
        return components.url!
    }
}

struct StatusOK: Decodable {
    var status: String
}
