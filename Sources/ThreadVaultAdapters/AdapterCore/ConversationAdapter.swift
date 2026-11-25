import Foundation
import ThreadVaultDomain

/// Provider adapter surface. UI reads `capabilities` and hides unavailable actions.
public protocol ConversationAdapter: Sendable {
    var identifier: String { get }
    var displayName: String { get }
    var capabilities: AdapterCapabilities { get }

    /// Roots this adapter cares about for FSEvents (empty = not watchable).
    var watchedPathPrefixes: [URL] { get }

    func discoverSources() async throws -> [DiscoveredSource]

    func importChanges(since: ImportCheckpoint?) -> AsyncThrowingStream<NormalizedEvent, Error>

    /// Import exactly these sources (as returned by `discoverSources`), emitting a
    /// `.checkpoint` for each one after its events. The importer decides which sources
    /// changed. Return `nil` if unsupported; the importer falls back to `importChanges`.
    func importSources(_ sources: [DiscoveredSource]) -> AsyncThrowingStream<NormalizedEvent, Error>?

    func continueConversation(
        locator: SourceLocator,
        prompt: OutgoingPrompt
    ) -> AsyncThrowingStream<LiveConversationEvent, Error>

    func openOriginal(locator: SourceLocator) async throws
}

extension ConversationAdapter {
    public var watchedPathPrefixes: [URL] { [] }

    public func require(_ capability: AdapterCapabilities, operation: String) throws {
        guard capabilities.contains(capability) else {
            throw AdapterError.unsupported(operation: operation)
        }
    }

    public func discoverSources() async throws -> [DiscoveredSource] {
        throw AdapterError.unsupported(operation: "discoverSources")
    }

    public func importChanges(since _: ImportCheckpoint?) -> AsyncThrowingStream<NormalizedEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish(throwing: AdapterError.unsupported(operation: "importChanges"))
        }
    }

    public func importSources(_: [DiscoveredSource]) -> AsyncThrowingStream<NormalizedEvent, Error>? {
        nil
    }

    public func continueConversation(
        locator _: SourceLocator,
        prompt _: OutgoingPrompt
    ) -> AsyncThrowingStream<LiveConversationEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish(throwing: AdapterError.unsupported(operation: "continueConversation"))
        }
    }

    public func openOriginal(locator _: SourceLocator) async throws {
        throw AdapterError.unsupported(operation: "openOriginal")
    }
}
