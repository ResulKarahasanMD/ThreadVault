import Foundation

/// Minimal HTTP surface so tests can inject fixtures without hitting a live Ollama daemon.
public protocol OllamaTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
    func bytes(for request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse)
}

public struct URLSessionOllamaTransport: OllamaTransport {
    public var session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }

    public func bytes(for request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        try await session.bytes(for: request)
    }
}

/// In-memory transport for unit tests.
public struct MockOllamaTransport: OllamaTransport {
    public var tagsJSON: Data
    public var chatNDJSON: Data
    public var statusCode: Int

    public init(tagsJSON: Data, chatNDJSON: Data, statusCode: Int = 200) {
        self.tagsJSON = tagsJSON
        self.chatNDJSON = chatNDJSON
        self.statusCode = statusCode
    }

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url ?? URL(string: "http://127.0.0.1:11434/api/tags")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        if url.path.hasSuffix("/api/tags") {
            return (tagsJSON, response)
        }
        return (chatNDJSON, response)
    }

    public func bytes(for request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        // URLSession.AsyncBytes can't be constructed easily — use a temp file session instead.
        let url = request.url ?? URL(string: "http://127.0.0.1:11434/api/chat")!
        let response = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/x-ndjson"]
        )!
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("threadvault-ollama-\(UUID().uuidString).ndjson")
        try chatNDJSON.write(to: tmp)
        let (bytes, _) = try await URLSession.shared.bytes(from: tmp)
        // Cleanup best-effort after a short delay would race; leave temp for OS cleanup.
        _ = response
        // Re-fetch via file URL response pairing:
        let fileResponse = HTTPURLResponse(
            url: url,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/x-ndjson"]
        )!
        return (bytes, fileResponse)
    }
}
