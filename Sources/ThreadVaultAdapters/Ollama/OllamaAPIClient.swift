import AdapterCore
import Foundation
import ThreadVaultDomain

public enum OllamaAPIClient {
    public static let defaultBaseURL = URL(string: "http://127.0.0.1:11434")!

    public static func listModels(
        baseURL: URL = defaultBaseURL,
        transport: any OllamaTransport
    ) async throws -> [OllamaModelInfo] {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/tags"))
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        let (data, response) = try await transport.data(for: request)
        try Self.requireOK(response, body: data)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = object["models"] as? [[String: Any]]
        else {
            throw AdapterError.unavailable(reason: "Ollama /api/tags returned unexpected JSON")
        }
        return models.compactMap { entry in
            let name = (entry["name"] as? String) ?? (entry["model"] as? String)
            guard let name, !name.isEmpty else { return nil }
            return OllamaModelInfo(
                name: name,
                digest: entry["digest"] as? String,
                size: (entry["size"] as? NSNumber)?.int64Value,
                modifiedAt: entry["modified_at"] as? String
            )
        }
    }

    /// Stream `/api/chat` NDJSON into live conversation events.
    public static func chatStream(
        baseURL: URL = defaultBaseURL,
        transport: any OllamaTransport,
        model: String,
        messages: [[String: String]]
    ) -> AsyncThrowingStream<LiveConversationEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                do {
                    var request = URLRequest(url: baseURL.appendingPathComponent("api/chat"))
                    request.httpMethod = "POST"
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.timeoutInterval = 600
                    let body: [String: Any] = [
                        "model": model,
                        "messages": messages,
                        "stream": true,
                    ]
                    request.httpBody = try JSONSerialization.data(withJSONObject: body)

                    let (bytes, response) = try await transport.bytes(for: request)
                    try Self.requireOK(response, body: Data())

                    var assistant = ""
                    var thinking = ""
                    for try await line in bytes.lines {
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty,
                              let data = trimmed.data(using: .utf8),
                              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                        else { continue }

                        if let error = object["error"] as? String {
                            continuation.yield(.stderr(error))
                            continuation.finish(throwing: AdapterError.unavailable(reason: error))
                            return
                        }

                        if let message = object["message"] as? [String: Any] {
                            if let content = message["content"] as? String, !content.isEmpty {
                                assistant += content
                                continuation.yield(.textDelta(content))
                            }
                            if let thought = message["thinking"] as? String, !thought.isEmpty {
                                thinking += thought
                                continuation.yield(.thinkingDelta(thought))
                            }
                        }

                        if object["done"] as? Bool == true {
                            if !assistant.isEmpty {
                                continuation.yield(
                                    .messageCompleted(
                                        role: .assistant,
                                        contentMarkdown: assistant,
                                        rawJSON: data
                                    )
                                )
                            }
                            continuation.yield(.finished(reason: "done"))
                            continuation.finish()
                            return
                        }
                    }

                    if !assistant.isEmpty {
                        continuation.yield(
                            .messageCompleted(
                                role: .assistant,
                                contentMarkdown: assistant,
                                rawJSON: nil
                            )
                        )
                    }
                    continuation.yield(.finished(reason: "eof"))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    public static func apiRole(for role: MessageRole) -> String {
        switch role {
        case .user: return "user"
        case .assistant, .thinking: return "assistant"
        case .system: return "system"
        case .tool: return "tool"
        case .unknown: return "user"
        }
    }

    private static func requireOK(_ response: URLResponse, body: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            let snippet = String(decoding: body.prefix(200), as: UTF8.self)
            throw AdapterError.unavailable(
                reason: "Ollama HTTP \(http.statusCode)\(snippet.isEmpty ? "" : ": \(snippet)")"
            )
        }
    }
}

public struct OllamaModelInfo: Sendable, Hashable {
    public var name: String
    public var digest: String?
    public var size: Int64?
    public var modifiedAt: String?

    public init(name: String, digest: String? = nil, size: Int64? = nil, modifiedAt: String? = nil) {
        self.name = name
        self.digest = digest
        self.size = size
        self.modifiedAt = modifiedAt
    }
}
