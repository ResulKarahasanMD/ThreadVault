import AdapterCore
import Foundation
import GRDB
import ThreadVaultAdapters
import ThreadVaultCrypto
import ThreadVaultDomain
import ThreadVaultStorage

public enum ImportError: Error, Sendable, Equatable {
    case missingConversationContext(messageID: String)
    case adapterFailed(String)
}

/// Runs discover → parse stream → validate → dedup → persist (batched) → index → checkpoint.
public actor ImportCoordinator {
    public let database: AppDatabase
    public let batchSize: Int

    public init(database: AppDatabase, batchSize: Int = 500) {
        self.database = database
        self.batchSize = max(1, batchSize)
    }

    /// Load persisted checkpoint for an adapter source, if any.
    public func loadCheckpoint(adapterID: String, sourceKey: String) throws -> ImportCheckpoint? {
        try database.dbPool.read { db in
            guard let record = try ImportCheckpointRecord.fetchOne(
                db,
                key: ["adapter_id": adapterID, "source_key": sourceKey]
            ) else {
                return nil
            }
            return ImportCheckpoint(
                adapterID: record.adapterID,
                sourceKey: record.sourceKey,
                cursor: record.cursor,
                lastRunAt: record.lastRunAt,
                lastError: record.lastError
            )
        }
    }

    /// Import events from one adapter stream (caller supplies checkpoint).
    @discardableResult
    public func importEvents(
        from stream: AsyncThrowingStream<NormalizedEvent, Error>,
        adapterID: String
    ) async throws -> ImportProgress {
        var progress = ImportProgress.zero
        var batch = PendingBatch()
        var contexts: [String: ConversationContext] = [:]

        do {
            for try await event in stream {
                try await handle(
                    event: event,
                    adapterID: adapterID,
                    progress: &progress,
                    batch: &batch,
                    contexts: &contexts
                )
                if batch.itemCount >= batchSize {
                    try await flush(batch: &batch, contexts: &contexts, progress: &progress)
                }
            }
            try await flush(batch: &batch, contexts: &contexts, progress: &progress)
            return progress
        } catch {
            // Persist any buffered work before surfacing the failure.
            try? await flush(batch: &batch, contexts: &contexts, progress: &progress)
            throw error
        }
    }

    /// Discover sources (if supported) and import each with its checkpoint.
    @discardableResult
    public func run(adapter: any ConversationAdapter) async throws -> ImportProgress {
        var aggregate = ImportProgress.zero

        let sources: [DiscoveredSource]
        do {
            sources = try await adapter.discoverSources()
        } catch AdapterError.unsupported {
            // Adapters without discover still may stream a default import.
            sources = [DiscoveredSource(sourceKey: "default", displayName: adapter.displayName)]
        }

        aggregate.discovered += sources.count

        for source in sources {
            let checkpoint = try loadCheckpoint(
                adapterID: adapter.identifier,
                sourceKey: source.sourceKey
            )
            let stream = adapter.importChanges(since: checkpoint)
            let partial = try await importEvents(from: stream, adapterID: adapter.identifier)
            aggregate.parsed += partial.parsed
            aggregate.inserted += partial.inserted
            aggregate.skipped += partial.skipped
            aggregate.quarantined += partial.quarantined
        }

        return aggregate
    }

    // MARK: - Private

    private struct ConversationContext: Sendable {
        var provider: String
        var externalID: String?
        var title: String
        /// Stable DB id after upsert (may differ from domain id when deduped).
        var persistedID: String
    }

    private struct PendingBatch {
        var conversations: [Conversation] = []
        var messages: [Message] = []
        var toolCalls: [ToolCall] = []
        var attachments: [Attachment] = []
        var codeArtifacts: [CodeArtifact] = []
        var quarantines: [QuarantineEvent] = []
        var checkpoint: ImportCheckpoint?

        var itemCount: Int {
            conversations.count
                + messages.count
                + toolCalls.count
                + attachments.count
                + codeArtifacts.count
                + quarantines.count
                + (checkpoint == nil ? 0 : 1)
        }

        mutating func removeAll() {
            conversations.removeAll(keepingCapacity: true)
            messages.removeAll(keepingCapacity: true)
            toolCalls.removeAll(keepingCapacity: true)
            attachments.removeAll(keepingCapacity: true)
            codeArtifacts.removeAll(keepingCapacity: true)
            quarantines.removeAll(keepingCapacity: true)
            checkpoint = nil
        }
    }

    private func handle(
        event: NormalizedEvent,
        adapterID: String,
        progress: inout ImportProgress,
        batch: inout PendingBatch,
        contexts: inout [String: ConversationContext]
    ) async throws {
        switch event {
        case .conversation(let conversation):
            progress.parsed += 1
            batch.conversations.append(conversation)
            contexts[conversation.id.rawValue.uuidString] = ConversationContext(
                provider: conversation.provider.description,
                externalID: conversation.externalID,
                title: conversation.title,
                persistedID: conversation.id.rawValue.uuidString
            )

        case .message(let message):
            progress.parsed += 1
            batch.messages.append(message)

        case .toolCall(let toolCall):
            progress.parsed += 1
            batch.toolCalls.append(toolCall)

        case .attachment(let attachment):
            progress.parsed += 1
            batch.attachments.append(attachment)

        case .codeArtifact(let artifact):
            progress.parsed += 1
            batch.codeArtifacts.append(artifact)

        case .quarantine(let quarantine):
            progress.quarantined += 1
            var event = quarantine
            if event.adapterID.isEmpty {
                event.adapterID = adapterID
            }
            batch.quarantines.append(event)

        case .checkpoint(let checkpoint):
            batch.checkpoint = checkpoint

        case .progress(let reported):
            progress.discovered = max(progress.discovered, reported.discovered)
            // Adapter-reported parsed is informational; coordinator owns insert/skip counts.
        }
    }

    private func flush(
        batch: inout PendingBatch,
        contexts: inout [String: ConversationContext],
        progress: inout ImportProgress
    ) async throws {
        guard batch.itemCount > 0 else { return }

        let snapshot = batch
        batch.removeAll()
        let contextsSnapshot = contexts

        let crypto = database.crypto
        let flushResult = try await database.dbPool.write { db -> (inserted: Int, skipped: Int, contexts: [String: ConversationContext]) in
            var localContexts = contextsSnapshot
            var inserted = 0
            var skipped = 0

            for conversation in snapshot.conversations {
                let record = DomainRecordMapper.conversationRecord(from: conversation)
                let result = try ConversationStore.upsert(record, db: db, crypto: crypto)
                let domainKey = conversation.id.rawValue.uuidString
                if let existing = try ConversationStore.findDuplicate(of: record, db: db) {
                    localContexts[domainKey] = ConversationContext(
                        provider: existing.provider,
                        externalID: existing.externalID,
                        title: conversation.title,
                        persistedID: existing.id
                    )
                }
                switch result {
                case .inserted, .updatedExisting:
                    inserted += 1
                case .keptExisting:
                    skipped += 1
                }
            }

            for message in snapshot.messages {
                let domainConversationID = message.conversationID.rawValue.uuidString
                let loaded = try Self.fetchContext(conversationID: domainConversationID, db: db, crypto: crypto)
                guard var context = localContexts[domainConversationID] ?? loaded else {
                    // Quarantine rather than abort the whole batch.
                    let quarantine = try ImportQuarantineRecord(
                        adapterID: "ImportCoordinator",
                        sourceFile: nil,
                        sourceLineNumber: nil,
                        sourceOffset: nil,
                        error: "missing conversation context for message",
                        rawBytes: message.rawJSON ?? Data()
                    ).sealed(using: crypto)
                    try quarantine.insert(db)
                    skipped += 1
                    continue
                }

                if let refreshed = localContexts[domainConversationID] {
                    context = refreshed
                }

                var record = DomainRecordMapper.messageRecord(
                    from: message,
                    provider: context.provider,
                    externalConversationID: context.externalID,
                    conversationTitle: context.title
                )
                // Rewrite FK to persisted conversation id after dedup.
                record.conversationID = context.persistedID

                let result = try MessageStore.upsert(record, db: db, crypto: crypto)
                switch result {
                case .inserted, .updatedExisting:
                    inserted += 1
                case .keptExisting:
                    skipped += 1
                }
            }

            for toolCall in snapshot.toolCalls {
                let record = DomainRecordMapper.toolCallRecord(from: toolCall)
                if try ToolCallRecord.fetchOne(db, key: record.id) == nil {
                    try record.insert(db)
                    inserted += 1
                } else {
                    try record.update(db)
                    inserted += 1
                }
            }

            for attachment in snapshot.attachments {
                let record = DomainRecordMapper.attachmentRecord(from: attachment)
                if try AttachmentRecord.fetchOne(db, key: record.id) == nil {
                    try record.insert(db)
                    inserted += 1
                } else {
                    try record.update(db)
                    inserted += 1
                }
            }

            for artifact in snapshot.codeArtifacts {
                let record = DomainRecordMapper.codeArtifactRecord(from: artifact)
                if try CodeArtifactRecord.fetchOne(db, key: record.id) == nil {
                    try record.insert(db)
                    inserted += 1
                } else {
                    try record.update(db)
                    inserted += 1
                }
            }

            for quarantine in snapshot.quarantines {
                let record = try ImportQuarantineRecord(
                    adapterID: quarantine.adapterID,
                    sourceFile: quarantine.sourceFile,
                    sourceLineNumber: quarantine.sourceLineNumber,
                    sourceOffset: quarantine.sourceOffset,
                    error: quarantine.errorDescription,
                    rawBytes: quarantine.rawBytes
                ).sealed(using: crypto)
                try record.insert(db)
            }

            if let checkpoint = snapshot.checkpoint {
                let record = ImportCheckpointRecord(
                    adapterID: checkpoint.adapterID,
                    sourceKey: checkpoint.sourceKey,
                    cursor: checkpoint.cursor,
                    lastRunAt: checkpoint.lastRunAt ?? Date(),
                    lastError: checkpoint.lastError
                )
                try record.save(db)
            }

            return (inserted, skipped, localContexts)
        }

        contexts = flushResult.contexts
        progress.inserted += flushResult.inserted
        progress.skipped += flushResult.skipped
    }

    nonisolated private static func fetchContext(
        conversationID: String,
        db: Database,
        crypto: VaultCryptoBox
    ) throws -> ConversationContext? {
        guard let row = try ConversationRecord.fetchOne(db, key: conversationID) else {
            return nil
        }
        let opened = try row.opened(using: crypto)
        return ConversationContext(
            provider: opened.provider,
            externalID: opened.externalID,
            title: opened.title,
            persistedID: opened.id
        )
    }
}
