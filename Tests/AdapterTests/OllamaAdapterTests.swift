import AdapterCore
import Foundation
import OllamaAdapter
import Testing
import ThreadVaultDomain

@Suite("OllamaAdapterTests")
struct OllamaAdapterTests {
    @Test("lists models from /api/tags fixture")
    func discoverModels() async throws {
        let transport = MockOllamaTransport(
            tagsJSON: tagsFixture,
            chatNDJSON: chatFixture
        )
        let adapter = OllamaSource(transport: transport)
        #expect(adapter.capabilities.contains(.continueConversation))
        #expect(adapter.capabilities.contains(.streaming))
        #expect(!adapter.capabilities.contains(.bulkImport))

        let sources = try await adapter.discoverSources()
        #expect(sources.map(\.sourceKey) == ["tinyllama:latest", "llama3.2:1b"])
    }

    @Test("streams chat NDJSON into LiveConversationEvent")
    func continueStream() async throws {
        let transport = MockOllamaTransport(
            tagsJSON: tagsFixture,
            chatNDJSON: chatFixture
        )
        let adapter = OllamaSource(transport: transport)

        var text = ""
        var finished = false
        for try await event in adapter.continueConversation(
            locator: SourceLocator(provider: .ollama),
            prompt: OutgoingPrompt(
                text: "Hi",
                model: "tinyllama:latest",
                priorMessages: [
                    OutgoingChatMessage(role: .user, content: "Earlier"),
                    OutgoingChatMessage(role: .assistant, content: "Before"),
                ]
            )
        ) {
            switch event {
            case .textDelta(let delta): text += delta
            case .finished: finished = true
            default: break
            }
        }
        #expect(text == "Hello from Ollama")
        #expect(finished)
    }

    @Test("requires a model name")
    func missingModel() async throws {
        let adapter = OllamaSource(
            transport: MockOllamaTransport(tagsJSON: tagsFixture, chatNDJSON: chatFixture)
        )
        var thrown: AdapterError?
        do {
            for try await _ in adapter.continueConversation(
                locator: SourceLocator(provider: .ollama),
                prompt: OutgoingPrompt(text: "hi")
            ) {}
        } catch let error as AdapterError {
            thrown = error
        }
        #expect(thrown == .invalidLocator("Ollama continue requires prompt.model (or locator.externalConversationID)"))
    }

    @Test("parses live /api/tags when daemon is reachable")
    func liveTagsIfAvailable() async throws {
        let adapter = OllamaSource()
        do {
            let sources = try await adapter.discoverSources()
            #expect(!sources.isEmpty)
        } catch {
            // Daemon down — fixture tests above already cover parsing.
            return
        }
    }
}

private let tagsFixture = Data(
    #"""
    {
      "models": [
        { "name": "tinyllama:latest", "model": "tinyllama:latest", "size": 100 },
        { "name": "llama3.2:1b", "model": "llama3.2:1b", "size": 200 }
      ]
    }
    """#.utf8
)

private let chatFixture = Data(
    #"""
    {"model":"tinyllama:latest","created_at":"2026-07-23T00:00:00Z","message":{"role":"assistant","content":"Hello "},"done":false}
    {"model":"tinyllama:latest","created_at":"2026-07-23T00:00:01Z","message":{"role":"assistant","content":"from Ollama"},"done":false}
    {"model":"tinyllama:latest","created_at":"2026-07-23T00:00:02Z","message":{"role":"assistant","content":""},"done":true}
    """#.utf8
)
