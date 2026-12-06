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
        try await importEvents(from: stream, adapterID: adapterID, fingerprints: [:])
    }

    /// `fingerprints` (source key -> fingerprint taken at discovery time) is stored next to
    /// the matching checkpoint; the adapter's own cursor is kept as it was emitted.
    private func importEvents(
        from stream: AsyncThrowingStream<NormalizedEvent, Error>,
        adapterID: String,
        fingerprints: [String: String]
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
                    fingerprints: fingerprints,
                    progress: &progress,
                    batch: &batch,
                    contexts: &contexts
                )
                if batch.itemCount >= batchSize {
                    try await flush(batch: &batch, adapterID: adapterID, contexts: &contexts, messageIDs: &messageIDs, progress: &progress)
                }
            }
            try await flush(batch: &batch, adapterID: adapterID, contexts: &contexts, messageIDs: &messageIDs, progress: &progress)
            return progress
        } catch {
            // Persist any buffered work before surfacing the failure.
            try? await flush(batch: &batch, adapterID: adapterID, contexts: &contexts, messageIDs: &messageIDs, progress: &progress)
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
        let stored = try loadFingerprints(adapterID: adapter.identifier)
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
                fingerprints: fingerprints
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

    private func loadFingerprints(adapterID: String) throws -> [String: String] {
        try database.dbPool.read { db in
            let records = try ImportCheckpointRecord
                .filter(Column("adapter_id") == adapterID)
                .fetchAll(db)
            var fingerprints: [String: String] = [:]
            for record in records {
                if let fingerprint = record.sourceFingerprint { fingerprints[record.sourceKey] = fingerprint }
            }
            return fingerprints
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

    /// A child row plus the source file of the conversation it was parsed with, so an
    /// orphan can be quarantined with enough context to be recovered.
    private struct Sourced<Value: Sendable>: Sendable {
        var value: Value
        var sourceFile: String?
    }

    private struct PendingCheckpoint: Sendable {
        var checkpoint: ImportCheckpoint
        var fingerprint: String?
    }

    private struct PendingBatch {
        var conversations: [Conversation] = []
        var messages: [Sourced<Message>] = []
        var toolCalls: [Sourced<ToolCall>] = []
        var attachments: [Sourced<Attachment>] = []
        var codeArtifacts: [Sourced<CodeArtifact>] = []
        var quarantines: [QuarantineEvent] = []
        var checkpoints: [PendingCheckpoint] = []
        /// Source file of the conversation most recently parsed (adapters emit a
        /// conversation before its messages and child rows).
        var currentSourceFile: String?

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
        fingerprints: [String: String],
        progress: inout ImportProgress,
        batch: inout PendingBatch,
        contexts: inout [String: ConversationContext]
    ) async throws {
        switch event {
        case .conversation(let conversation):
            progress.parsed += 1
            batch.conversations.append(conversation)
            batch.currentSourceFile = conversation.sourceLocator.localFilePath
            contexts[conversation.id.rawValue.uuidString] = ConversationContext(
                provider: conversation.provider.description,
                externalID: conversation.externalID,
                title: conversation.title,
                persistedID: conversation.id.rawValue.uuidString
            )

        case .message(let message):
            progress.parsed += 1
            batch.messages.append(Sourced(value: message, sourceFile: batch.currentSourceFile))

        case .toolCall(let toolCall):
            progress.parsed += 1
            batch.toolCalls.append(Sourced(value: toolCall, sourceFile: batch.currentSourceFile))

        case .attachment(let attachment):
            progress.parsed += 1
            batch.attachments.append(Sourced(value: attachment, sourceFile: batch.currentSourceFile))

        case .codeArtifact(let artifact):
            progress.parsed += 1
            batch.codeArtifacts.append(Sourced(value: artifact, sourceFile: batch.currentSourceFile))

        case .quarantine(let quarantine):
            progress.quarantined += 1
            var event = quarantine
            if event.adapterID.isEmpty {
                event.adapterID = adapterID
            }
            batch.quarantines.append(event)

        case .checkpoint(let checkpoint):
            // Keep every checkpoint: one per source, not just the last of the batch.
            batch.checkpoints.append(
                PendingCheckpoint(checkpoint: checkpoint, fingerprint: fingerprints[checkpoint.sourceKey])
            )

        case .progress(let reported):
            progress.discovered = max(progress.discovered, reported.discovered)
            // Adapter-reported parsed is informational; coordinator owns insert/skip counts.
        }
    }

    private func flush(
        batch: inout PendingBatch,
        adapterID: String,
        contexts: inout [String: ConversationContext],
        messageIDs: inout [String: String],
        progress: inout ImportProgress
    ) async throws {
        guard batch.itemCount > 0 else { return }

        let snapshot = batch
        batch.removeAll()

        let crypto = database.crypto
        let flushResult: FlushResult
        do {
            // Read-only views for the transaction: the message-ID map spans the whole run, so
            // mutating a copy of it here would copy every earlier mapping on each flush.
            let contextsSnapshot = contexts
            let knownMessageIDs = messageIDs
            flushResult = try await database.dbPool.write { db -> FlushResult in
                try Self.write(
                    snapshot,
                    adapterID: adapterID,
                    contexts: contextsSnapshot,
                    knownMessageIDs: knownMessageIDs,
                    crypto: crypto,
                    db: db
                )
            }
        }

        contexts.merge(flushResult.contexts) { _, new in new }
        messageIDs.merge(flushResult.messageIDs) { _, new in new }
        progress.inserted += flushResult.inserted
        progress.skipped += flushResult.skipped
        progress.quarantined += flushResult.quarantined
    }

    private struct FlushResult: Sendable {
        var inserted = 0
        var skipped = 0
        /// Quarantine rows the coordinator itself created (orphans, missing context).
        var quarantined = 0
        /// Only the entries this flush added or changed.
        var contexts: [String: ConversationContext] = [:]
        var messageIDs: [String: String] = [:]
    }

    /// Payload of a coordinator-generated quarantine row: the whole child record, so it
    /// can be re-imported once its parent exists.
    private struct OrphanPayload<Value: Encodable>: Encodable {
        var kind: String
        var reason: String
        var record: Value
    }

    nonisolated private static func write(
        _ snapshot: PendingBatch,
        adapterID: String,
        contexts: [String: ConversationContext],
        knownMessageIDs: [String: String],
        crypto: VaultCryptoBox,
        db: Database
    ) throws -> FlushResult {
        var result = FlushResult()

        func context(for domainID: String) -> ConversationContext? {
            result.contexts[domainID] ?? contexts[domainID]
        }
        func mappedMessageID(_ domainID: String) -> String? {
            result.messageIDs[domainID] ?? knownMessageIDs[domainID]
        }
        // Child rows reference the domain message id; after dedup the message may live
        // under another primary key. Resolve it, or report it missing.
        func persistedMessageID(for domainID: String) throws -> String? {
            if let mapped = mappedMessageID(domainID) { return mapped }
            if try MessageRecord.exists(db, key: domainID) { return domainID }
            return nil
        }
        func persistedConversationID(for domainID: String) -> String {
            context(for: domainID)?.persistedID ?? domainID
        }
        func quarantine<Value: Encodable>(
            _ kind: String,
            reason: String,
            record: Value,
            sourceFile: String?
        ) throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let payload = try encoder.encode(OrphanPayload(kind: kind, reason: reason, record: record))
            try insertQuarantine(
                ImportQuarantineRecord(
                    id: quarantineID(
                        adapterID: adapterID,
                        sourceFile: sourceFile,
                        sourceLineNumber: nil,
                        sourceOffset: nil,
                        error: reason,
                        rawBytes: payload
                    ),
                    adapterID: adapterID,
                    sourceFile: sourceFile,
                    error: reason,
                    rawBytes: payload
                ),
                crypto: crypto,
                db: db
            )
            result.quarantined += 1
        }

        for conversation in snapshot.conversations {
            let record = DomainRecordMapper.conversationRecord(from: conversation)
            let upsert = try ConversationStore.upsert(record, db: db, crypto: crypto)
            let domainKey = conversation.id.rawValue.uuidString
            if let existing = try ConversationStore.findDuplicate(of: record, db: db) {
                result.contexts[domainKey] = ConversationContext(
                    provider: existing.provider,
                    externalID: existing.externalID,
                    title: conversation.title,
                    persistedID: existing.id
                )
            }
            switch upsert {
            case .inserted, .updatedExisting:
                result.inserted += 1
            case .keptExisting:
                result.skipped += 1
            }
        }

        for sourced in snapshot.messages {
            let message = sourced.value
            let domainConversationID = message.conversationID.rawValue.uuidString
            let loaded = try fetchContext(conversationID: domainConversationID, db: db, crypto: crypto)
            guard let context = context(for: domainConversationID) ?? loaded else {
                // Quarantine rather than abort the whole batch.
                try quarantine(
                    "message",
                    reason: "missing conversation context for message",
                    record: message,
                    sourceFile: sourced.sourceFile
                )
                continue
            }

            var record = DomainRecordMapper.messageRecord(
                from: message,
                provider: context.provider,
                externalConversationID: context.externalID,
                conversationTitle: context.title
            )
            // Rewrite FKs to persisted ids after dedup: the conversation, and the parent
            // message, which may itself live under an older id. A parent that is not stored
            // at all is dropped rather than failing the foreign key.
            record.conversationID = context.persistedID
            if let parent = record.parentMessageID {
                record.parentMessageID = try persistedMessageID(for: parent)
            }

            let (upsert, persistedMessageID) = try MessageStore.upsertResolvingID(
                record,
                db: db,
                crypto: crypto
            )
            result.messageIDs[message.id.rawValue.uuidString] = persistedMessageID
            switch upsert {
            case .inserted, .updatedExisting:
                result.inserted += 1
            case .keptExisting:
                result.skipped += 1
            }
        }

        // Existing tool calls already matched in this flush, so two identical calls on one
        // message each keep their own row.
        var claimedToolCalls: Set<String> = []
        for sourced in snapshot.toolCalls {
            let toolCall = sourced.value
            var record = DomainRecordMapper.toolCallRecord(from: toolCall)
            guard let messageID = try persistedMessageID(for: record.messageID) else {
                try quarantine(
                    "toolCall",
                    reason: "missing parent message for tool call",
                    record: toolCall,
                    sourceFile: sourced.sourceFile
                )
                continue
            }
            let remapped = messageID != record.messageID
            record.messageID = messageID
            if try ToolCallRecord.exists(db, key: record.id) {
                try record.update(db)
            } else if remapped, let existingID = try matchingToolCallID(
                for: record,
                excluding: claimedToolCalls,
                db: db
            ) {
                // The message lives under an older id, and so do its tool calls: their ids
                // were derived from that id (or were random), never from the incoming one.
                record.id = existingID
                try record.update(db)
            } else {
                try record.insert(db)
            }
            claimedToolCalls.insert(record.id)
            result.inserted += 1
        }

        for sourced in snapshot.attachments {
            let attachment = sourced.value
            var record = DomainRecordMapper.attachmentRecord(from: attachment)
            guard let messageID = try persistedMessageID(for: record.messageID) else {
                try quarantine(
                    "attachment",
                    reason: "missing parent message for attachment",
                    record: attachment,
                    sourceFile: sourced.sourceFile
                )
                continue
            }
            record.messageID = messageID
            record.conversationID = persistedConversationID(for: record.conversationID)
            if try AttachmentRecord.fetchOne(db, key: record.id) == nil {
                try record.insert(db)
            } else {
                try record.update(db)
            }
            result.inserted += 1
        }

        for sourced in snapshot.codeArtifacts {
            let artifact = sourced.value
            var record = DomainRecordMapper.codeArtifactRecord(from: artifact)
            guard let messageID = try persistedMessageID(for: record.messageID) else {
                try quarantine(
                    "codeArtifact",
                    reason: "missing parent message for code artifact",
                    record: artifact,
                    sourceFile: sourced.sourceFile
                )
                continue
            }
            record.messageID = messageID
            record.conversationID = persistedConversationID(for: record.conversationID)
            if try CodeArtifactRecord.fetchOne(db, key: record.id) == nil {
                try record.insert(db)
            } else {
                try record.update(db)
            }
            result.inserted += 1
        }

        for event in snapshot.quarantines {
            try insertQuarantine(
                ImportQuarantineRecord(
                    id: quarantineID(
                        adapterID: event.adapterID,
                        sourceFile: event.sourceFile,
                        sourceLineNumber: event.sourceLineNumber,
                        sourceOffset: event.sourceOffset,
                        error: event.errorDescription,
                        rawBytes: event.rawBytes
                    ),
                    adapterID: event.adapterID,
                    sourceFile: event.sourceFile,
                    sourceLineNumber: event.sourceLineNumber,
                    sourceOffset: event.sourceOffset,
                    error: event.errorDescription,
                    rawBytes: event.rawBytes
                ),
                crypto: crypto,
                db: db
            )
        }

        for pending in snapshot.checkpoints {
            let checkpoint = pending.checkpoint
            try ImportCheckpointRecord(
                adapterID: checkpoint.adapterID,
                sourceKey: checkpoint.sourceKey,
                cursor: checkpoint.cursor,
                lastRunAt: checkpoint.lastRunAt ?? Date(),
                lastError: checkpoint.lastError,
                sourceFingerprint: pending.fingerprint
            ).save(db)
        }

        return result
    }

    /// An existing, not yet claimed tool call on the same message with the same tool and
    /// arguments (tool calls are stored unencrypted).
    nonisolated private static func matchingToolCallID(
        for record: ToolCallRecord,
        excluding claimed: Set<String>,
        db: Database
    ) throws -> String? {
        let candidates = try String.fetchAll(
            db,
            sql: """
            SELECT id FROM tool_call
            WHERE message_id = ? AND tool_name = ? AND arguments_json = ?
            ORDER BY rowid
            """,
            arguments: [record.messageID, record.toolName, record.argumentsJSON]
        )
        return candidates.first { !claimed.contains($0) }
    }

    /// Stable id for a quarantine row, so replaying an unchanged or appended source does
    /// not add the same record again.
    nonisolated private static func quarantineID(
        adapterID: String,
        sourceFile: String?,
        sourceLineNumber: Int?,
        sourceOffset: Int?,
        error: String,
        rawBytes: Data
    ) -> String {
        let seed = [
            "quarantine",
            adapterID,
            sourceFile ?? "",
            sourceLineNumber.map(String.init) ?? "",
            sourceOffset.map(String.init) ?? "",
            error,
            ContentHasher.hash(rawBytes).rawValue,
        ].joined(separator: "|")
        return QuarantineID.derived(fromSeed: seed).rawValue.uuidString
    }

    nonisolated private static func insertQuarantine(
        _ record: ImportQuarantineRecord,
        crypto: VaultCryptoBox,
        db: Database
    ) throws {
        try record.sealed(using: crypto).insert(db, onConflict: .ignore)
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

private struct QuarantineID: ThreadVaultID {
    let rawValue: UUID
    init(rawValue: UUID) { self.rawValue = rawValue }
}
