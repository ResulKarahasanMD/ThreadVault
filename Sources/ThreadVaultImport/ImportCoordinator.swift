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
        try await importEvents(from: stream, adapterID: adapterID, cursorOverrides: [:])
    }

    /// `cursorOverrides` (source key -> cursor) replaces the cursor of matching checkpoint
    /// events, so the stored cursor is the fingerprint taken at discovery time.
    private func importEvents(
        from stream: AsyncThrowingStream<NormalizedEvent, Error>,
        adapterID: String,
        cursorOverrides: [String: String]
    ) async throws -> ImportProgress {
        var progress = ImportProgress.zero
        var batch = PendingBatch()
        var contexts: [String: ConversationContext] = [:]
        // Domain message id -> persisted message id (differs after dedup). Spans batches.
        var messageIDs: [String: String] = [:]

        do {
            for try await event in stream {
                try await handle(
                    event: event,
                    adapterID: adapterID,
                    cursorOverrides: cursorOverrides,
                    progress: &progress,
                    batch: &batch,
                    contexts: &contexts
                )
                if batch.itemCount >= batchSize {
                    try await flush(batch: &batch, contexts: &contexts, messageIDs: &messageIDs, progress: &progress)
                }
            }
            try await flush(batch: &batch, contexts: &contexts, messageIDs: &messageIDs, progress: &progress)
            return progress
        } catch {
            // Persist any buffered work before surfacing the failure.
            try? await flush(batch: &batch, contexts: &contexts, messageIDs: &messageIDs, progress: &progress)
            throw error
        }
    }

    /// Discover sources (if supported) and import the ones that changed.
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

        guard !sources.isEmpty else { return aggregate }

        // Preferred path: the adapter imports exactly the sources whose fingerprint
        // (mtime + size) differs from the stored checkpoint, so unchanged files are not
        // parsed again and a changed or new file is picked up wherever it sorts.
        let stored = try loadCheckpointCursors(adapterID: adapter.identifier)
        var fingerprints: [String: String] = [:]
        let stale = sources.filter { source in
            guard let fingerprint = Self.fingerprint(of: source) else { return true }
            fingerprints[source.sourceKey] = fingerprint
            return stored[source.sourceKey] != fingerprint
        }

        let partial: ImportProgress
        if let stream = adapter.importSources(stale) {
            guard !stale.isEmpty else { return aggregate }
            partial = try await importEvents(
                from: stream,
                adapterID: adapter.identifier,
                cursorOverrides: fingerprints
            )
        } else {
            // Legacy path: `importChanges(since:)` walks every source past the cursor
            // itself, so call it once (per-source calls re-parsed later sources, O(n²)).
            // Its cursor is a sort-order watermark, which cannot express "this file
            // changed"; with several sources re-import all and let dedup sort it out.
            let checkpoint = sources.count == 1
                ? try loadCheckpoint(adapterID: adapter.identifier, sourceKey: sources[0].sourceKey)
                : nil
            partial = try await importEvents(
                from: adapter.importChanges(since: checkpoint),
                adapterID: adapter.identifier
            )
        }
        aggregate.parsed += partial.parsed
        aggregate.inserted += partial.inserted
        aggregate.skipped += partial.skipped
        aggregate.quarantined += partial.quarantined

        return aggregate
    }

    /// Change fingerprint of a discovered source; `nil` when it has no modification date.
    nonisolated static func fingerprint(of source: DiscoveredSource) -> String? {
        guard let modified = source.lastModified else { return nil }
        return "v1:\(modified.timeIntervalSince1970):\(source.estimatedBytes ?? -1)"
    }

    private func loadCheckpointCursors(adapterID: String) throws -> [String: String] {
        try database.dbPool.read { db in
            let records = try ImportCheckpointRecord
                .filter(Column("adapter_id") == adapterID)
                .fetchAll(db)
            var cursors: [String: String] = [:]
            for record in records {
                if let cursor = record.cursor { cursors[record.sourceKey] = cursor }
            }
            return cursors
        }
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
        var checkpoints: [ImportCheckpoint] = []

        var itemCount: Int {
            conversations.count
                + messages.count
                + toolCalls.count
                + attachments.count
                + codeArtifacts.count
                + quarantines.count
                + checkpoints.count
        }

        mutating func removeAll() {
            conversations.removeAll(keepingCapacity: true)
            messages.removeAll(keepingCapacity: true)
            toolCalls.removeAll(keepingCapacity: true)
            attachments.removeAll(keepingCapacity: true)
            codeArtifacts.removeAll(keepingCapacity: true)
            quarantines.removeAll(keepingCapacity: true)
            checkpoints.removeAll(keepingCapacity: true)
        }
    }

    private func handle(
        event: NormalizedEvent,
        adapterID: String,
        cursorOverrides: [String: String],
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

        case .checkpoint(var checkpoint):
            // Keep every checkpoint: one per source, not just the last of the batch.
            if let cursor = cursorOverrides[checkpoint.sourceKey] {
                checkpoint.cursor = cursor
            }
            batch.checkpoints.append(checkpoint)

        case .progress(let reported):
            progress.discovered = max(progress.discovered, reported.discovered)
            // Adapter-reported parsed is informational; coordinator owns insert/skip counts.
        }
    }

    private func flush(
        batch: inout PendingBatch,
        contexts: inout [String: ConversationContext],
        messageIDs: inout [String: String],
        progress: inout ImportProgress
    ) async throws {
        guard batch.itemCount > 0 else { return }

        let snapshot = batch
        batch.removeAll()
        let contextsSnapshot = contexts
        let messageIDsSnapshot = messageIDs

        let crypto = database.crypto
        let flushResult = try await database.dbPool.write { db -> (inserted: Int, skipped: Int, contexts: [String: ConversationContext], messageIDs: [String: String]) in
            var localContexts = contextsSnapshot
            var localMessageIDs = messageIDsSnapshot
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

                let (result, persistedMessageID) = try MessageStore.upsertResolvingID(
                    record,
                    db: db,
                    crypto: crypto
                )
                localMessageIDs[message.id.rawValue.uuidString] = persistedMessageID
                switch result {
                case .inserted, .updatedExisting:
                    inserted += 1
                case .keptExisting:
                    skipped += 1
                }
            }

            // Child rows reference the domain message id; after dedup the message may live
            // under another primary key. Resolve it, or quarantine instead of failing the FK
            // and aborting the whole import.
            func persistedMessageID(for domainID: String) throws -> String? {
                if let mapped = localMessageIDs[domainID] { return mapped }
                if try MessageRecord.exists(db, key: domainID) { return domainID }
                return nil
            }
            func persistedConversationID(for domainID: String) -> String {
                localContexts[domainID]?.persistedID ?? domainID
            }
            func quarantineOrphan(_ kind: String, rawBytes: Data) throws {
                try ImportQuarantineRecord(
                    adapterID: "ImportCoordinator",
                    sourceFile: nil,
                    sourceLineNumber: nil,
                    sourceOffset: nil,
                    error: "missing parent message for \(kind)",
                    rawBytes: rawBytes
                ).sealed(using: crypto).insert(db)
                skipped += 1
            }

            for toolCall in snapshot.toolCalls {
                var record = DomainRecordMapper.toolCallRecord(from: toolCall)
                guard let messageID = try persistedMessageID(for: record.messageID) else {
                    try quarantineOrphan("tool call", rawBytes: record.argumentsJSON)
                    continue
                }
                record.messageID = messageID
                if try ToolCallRecord.fetchOne(db, key: record.id) == nil {
                    try record.insert(db)
                    inserted += 1
                } else {
                    try record.update(db)
                    inserted += 1
                }
            }

            for attachment in snapshot.attachments {
                var record = DomainRecordMapper.attachmentRecord(from: attachment)
                guard let messageID = try persistedMessageID(for: record.messageID) else {
                    try quarantineOrphan("attachment", rawBytes: Data(record.originalSource.utf8))
                    continue
                }
                record.messageID = messageID
                record.conversationID = persistedConversationID(for: record.conversationID)
                if try AttachmentRecord.fetchOne(db, key: record.id) == nil {
                    try record.insert(db)
                    inserted += 1
                } else {
                    try record.update(db)
                    inserted += 1
                }
            }

            for artifact in snapshot.codeArtifacts {
                var record = DomainRecordMapper.codeArtifactRecord(from: artifact)
                guard let messageID = try persistedMessageID(for: record.messageID) else {
                    try quarantineOrphan("code artifact", rawBytes: Data(record.filePath.utf8))
                    continue
                }
                record.messageID = messageID
                record.conversationID = persistedConversationID(for: record.conversationID)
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

            for checkpoint in snapshot.checkpoints {
                let record = ImportCheckpointRecord(
                    adapterID: checkpoint.adapterID,
                    sourceKey: checkpoint.sourceKey,
                    cursor: checkpoint.cursor,
                    lastRunAt: checkpoint.lastRunAt ?? Date(),
                    lastError: checkpoint.lastError
                )
                try record.save(db)
            }

            return (inserted, skipped, localContexts, localMessageIDs)
        }

        contexts = flushResult.contexts
        messageIDs = flushResult.messageIDs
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
