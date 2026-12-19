import Foundation
import Testing
@testable import BoltunKit

@MainActor
struct AgentHTTPServerTests {
    @Test func validatesAddresses() {
        #expect(AgentHTTPServer.validAddress("127.0.0.1"))
        #expect(AgentHTTPServer.validAddress("192.168.1.2"))
        #expect(!AgentHTTPServer.validAddress("0.0.0.0"))
        #expect(!AgentHTTPServer.validAddress("224.0.0.1"))
        #expect(!AgentHTTPServer.validAddress("localhost"))
        #expect(!AgentHTTPServer.validAddress("127.00.0.1"))
    }

    @Test func servesOnlyAuthorizedRequestsOnLoopback() async throws {
        let server = AgentHTTPServer()
        defer { server.stop() }
        let port = try await server.start(address: "127.0.0.1", port: 0, token: "sample") { method, path, body in
            if path == "/instructions" { return (200, Data("Guide".utf8)) }
            return (method == "POST" ? 200 : 405, body)
        }
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 5
        let client = URLSession(configuration: config)
        defer { client.invalidateAndCancel() }
        func fetch(_ method: String, _ path: String, auth: String? = nil, headers: [String: String] = [:]) async throws -> Int {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/\(path)")!)
            request.httpMethod = method
            request.allHTTPHeaderFields = headers
            if let auth { request.setValue("Bearer \(auth)", forHTTPHeaderField: "Authorization") }
            if method == "POST" { request.httpBody = Data("{}".utf8) }
            let (data, response) = try await client.data(for: request)
            let http = try #require(response as? HTTPURLResponse)
            #expect(http.value(forHTTPHeaderField: "Cache-Control") == "no-store")
            if http.statusCode == 200 { #expect(String(decoding: data, as: UTF8.self) == (method == "GET" ? "Guide" : "{}")) }
            return http.statusCode
        }
        #expect(try await fetch("GET", "instructions") == 200)
        #expect(try await fetch("POST", "mcp") == 401)
        #expect(try await fetch("POST", "mcp", auth: "wrong") == 401)
        #expect(try await fetch("GET", "mcp", auth: "sample") == 405)
        #expect(try await fetch("POST", "mcp", auth: "sample", headers: ["Origin": "https://example.com"]) == 400)
        #expect(try await fetch("POST", "mcp", auth: "sample", headers: ["MCP-Protocol-Version": "bad"]) == 400)
        #expect(try await fetch("POST", "mcp", auth: "sample") == 200)
        server.stop()
        await #expect(throws: (any Error).self) { try await fetch("POST", "mcp", auth: "sample") }
    }
}
