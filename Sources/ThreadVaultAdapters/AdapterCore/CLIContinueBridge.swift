import Foundation
import ThreadVaultDomain
import ThreadVaultProcess

/// Maps one NDJSON object from a CLI stream into zero or more live events.
public protocol CLIStreamMapper: Sendable {
    func mapJSON(_ data: Data) -> [LiveConversationEvent]
}

/// Runs a ProcessRequest and translates stdout/stderr into `LiveConversationEvent`s.
public enum CLIContinueBridge {
    public static func run(
        request: ProcessRequest,
        mapper: any CLIStreamMapper,
        supervisor: ProcessSupervisor = ProcessSupervisor(),
        chunkSink: (any ProcessChunkSink)? = nil
    ) -> AsyncThrowingStream<LiveConversationEvent, Error> {
        AsyncThrowingStream { continuation in
            Task {
                var assistantBuffer = ""
                do {
                    for try await event in await supervisor.run(request, chunkSink: chunkSink) {
                        switch event {
                        case .stdoutJSON(let data):
                            let mapped = mapper.mapJSON(data)
                            for live in mapped {
                                if case .textDelta(let delta) = live {
                                    assistantBuffer += delta
                                }
                                if case .messageCompleted(_, let content, _) = live {
                                    assistantBuffer = content
                                }
                                continuation.yield(live)
                            }
                        case .stdoutLine(let line):
                            // Non-JSON fallback: treat as plain text delta.
                            if !line.isEmpty {
                                assistantBuffer += line
                                continuation.yield(.textDelta(line))
                            }
                        case .stderrLine(let line):
                            continuation.yield(.stderr(line))
                        case .exited(let code):
                            if !assistantBuffer.isEmpty {
                                continuation.yield(
                                    .messageCompleted(
                                        role: .assistant,
                                        contentMarkdown: assistantBuffer,
                                        rawJSON: nil
                                    )
                                )
                            }
                            continuation.yield(.finished(reason: code == 0 ? "exit:0" : "exit:\(code)"))
                            continuation.finish()
                            return
                        case .timedOut:
                            continuation.yield(.finished(reason: "timedOut"))
                            continuation.finish(throwing: ProcessError.timedOut)
                            return
                        case .cancelled:
                            continuation.yield(.finished(reason: "cancelled"))
                            continuation.finish()
                            return
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
    }

    public static func resolveSessionID(from locator: SourceLocator) throws -> String {
        if let id = locator.sessionID, !id.isEmpty { return id }
        if let id = locator.externalConversationID, !id.isEmpty { return id }
        throw AdapterError.invalidLocator("missing sessionID for continueConversation")
    }

    public static func resolveExecutable(name: String, override: URL?) throws -> URL {
        if let override {
            try ExecutableResolver.validate(override)
            return override
        }
        do {
            return try ExecutableResolver.resolve(nameOrPath: name)
        } catch {
            throw AdapterError.unavailable(reason: "CLI not found: \(name)")
        }
    }
}
