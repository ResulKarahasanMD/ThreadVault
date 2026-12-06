import Foundation

/// Pull-based producer for `importChanges`: a source is loaded only when the consumer asks
/// for the next event, so at most one source's events are in memory at a time.
///
/// A push-based `AsyncThrowingStream { continuation in … }` has no backpressure: the
/// adapter parses every file as fast as it can while the importer writes to SQLite, and
/// the stream buffers the difference (several GB on a large `~/.claude/projects`).
public actor SourceEventPump {
    public typealias Discover = @Sendable () async throws -> [DiscoveredSource]
    public typealias Load = @Sendable (DiscoveredSource) throws -> [NormalizedEvent]

    private let discover: Discover
    private let load: Load
    private var pending: ArraySlice<DiscoveredSource>?
    private var buffer: [NormalizedEvent] = []
    private var position = 0

    public init(discover: @escaping Discover, load: @escaping Load) {
        self.discover = discover
        self.load = load
    }

    /// Next event, or `nil` when every source is exhausted. Call from a single consumer.
    public func next() async throws -> NormalizedEvent? {
        if pending == nil {
            pending = try await discover()[...]
        }
        while position >= buffer.count {
            // Release the consumed events before parsing the next source, so two large
            // sources are never in memory at once.
            buffer = []
            position = 0
            guard let source = pending?.popFirst() else {
                return nil
            }
            buffer = try load(source)
        }
        defer { position += 1 }
        return buffer[position]
    }

    /// Stream that pulls from this pump one event per `next()` on the consumer side.
    public nonisolated func stream() -> AsyncThrowingStream<NormalizedEvent, Error> {
        AsyncThrowingStream(unfolding: { try await self.next() })
    }
}
