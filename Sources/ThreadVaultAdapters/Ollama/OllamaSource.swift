import AdapterCore
import Foundation
import ThreadVaultDomain

/// Local Ollama — ThreadVault owns history; chat via `POST /api/chat` (stream).
public struct OllamaSource: ConversationAdapter {
    public let identifier = "Ollama"
    public let displayName = "Ollama"
    public let capabilities: AdapterCapabilities = [
        .continueConversation,
        .streaming,
    ]

    public var baseURL: URL
    public var transport: any OllamaTransport

    public init(
        baseURL: URL = OllamaAPIClient.defaultBaseURL,
        transport: any OllamaTransport = URLSessionOllamaTransport()
    ) {
        self.baseURL = baseURL
        self.transport = transport
    }

    public func discoverSources() async throws -> [DiscoveredSource] {
        let models = try await OllamaAPIClient.listModels(baseURL: baseURL, transport: transport)
        return models.map { model in
            DiscoveredSource(
                sourceKey: model.name,
                displayName: model.name,
                path: nil,
                lastModified: nil,
                estimatedBytes: model.size
            )
        }
    }

    public func continueConversation(
        locator: SourceLocator,
        prompt: OutgoingPrompt
    ) -> AsyncThrowingStream<LiveConversationEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                do {
                    try self.require(.continueConversation, operation: "continueConversation")
                    let model = try Self.resolveModel(locator: locator, prompt: prompt)
                    var messages: [[String: String]] = prompt.priorMessages.map { turn in
                        [
                            "role": OllamaAPIClient.apiRole(for: turn.role),
                            "content": turn.content,
                        ]
                    }
                    messages.append([
                        "role": "user",
                        "content": prompt.text,
                    ])

                    for try await event in OllamaAPIClient.chatStream(
                        baseURL: self.baseURL,
                        transport: self.transport,
                        model: model,
                        messages: messages
                    ) {
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    private static func resolveModel(locator: SourceLocator, prompt: OutgoingPrompt) throws -> String {
        if let model = prompt.model, !model.isEmpty { return model }
        if let model = locator.externalConversationID, !model.isEmpty { return model }
        throw AdapterError.invalidLocator("Ollama continue requires prompt.model (or locator.externalConversationID)")
    }
}
