import Foundation
import GRDB
import ThreadVaultCrypto

public enum StorageError: Error, Sendable, Equatable {
    case applicationSupportUnavailable
    case migrationFailed(String)
    case invalidContentHashValue(String)
    case invalidIdentifier(String)
}

/// Opens and migrates the ThreadVault SQLite database.
public struct AppDatabase: Sendable {
    public let dbPool: DatabasePool
    public let paths: AppSupportPaths
    /// Field/blob cipher — sensitive columns are sealed at rest.
    public let crypto: VaultCryptoBox

    public init(dbPool: DatabasePool, paths: AppSupportPaths, crypto: VaultCryptoBox) {
        self.dbPool = dbPool
        self.paths = paths
        self.crypto = crypto
    }

    public static func open(
        paths: AppSupportPaths,
        crypto: VaultCryptoBox? = nil
    ) throws -> AppDatabase {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: paths.rootDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: paths.objectsDirectory, withIntermediateDirectories: true)

        var configuration = Configuration()
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA foreign_keys = ON")
        }

        let dbPool = try DatabasePool(path: paths.databaseURL.path, configuration: configuration)
        try dbPool.write { db in
            try db.execute(sql: "PRAGMA journal_mode = WAL")
            try db.execute(sql: "PRAGMA foreign_keys = ON")
        }

        try AppMigrations.migrator.migrate(dbPool)
        let box = try crypto ?? VaultCryptoBox.keychainDefault()
        try MessageSearchIndex.rebuildIfNeeded(dbPool: dbPool, crypto: box)
        return AppDatabase(dbPool: dbPool, paths: paths, crypto: box)
    }

    /// Temporary on-disk database for unit tests (WAL + migrator + ephemeral key).
    public static func openTemporary(crypto: VaultCryptoBox = .ephemeral()) throws -> AppDatabase {
        try open(paths: AppSupportPaths.temporary(), crypto: crypto)
    }
}

public enum AppMigrations {
    /// Append-only. Never edit a registered migration after it has been committed.
    public static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_initial") { db in
            try migrateV1(db)
        }
        migrator.registerMigration("v2_fts_cas_dedup") { db in
            try migrateV2(db)
        }
        migrator.registerMigration("v3_plaintext_fts") { db in
            try migrateV3(db)
        }
        migrator.registerMigration("v4_stars_saved_filters") { db in
            try migrateV4(db)
        }
        migrator.registerMigration("v5_child_row_indexes") { db in
            try migrateV5(db)
        }
        migrator.registerMigration("v6_checkpoint_fingerprint") { db in
            try migrateV6(db)
        }
        return migrator
    }

    /// Test helper: applies only the committed v1 schema (for migrate-to-head fixtures).
    public static var v1OnlyMigrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_initial") { db in
            try migrateV1(db)
        }
        return migrator
    }

    public static let latestMigrationIdentifier = "v6_checkpoint_fingerprint"
}

private func migrateV1(_ db: Database) throws {
    try db.create(table: "provider_account") { t in
        t.primaryKey("id", .text)
        t.column("provider", .text).notNull()
        t.column("display_name", .text).notNull()
        t.column("account_hint", .text)
        t.column("auth_owner_kind", .text).notNull() // officialApp | officialCLI | none
        t.column("auth_owner_value", .text)
        t.column("adapter_identifier", .text).notNull()
        t.column("is_enabled", .boolean).notNull().defaults(to: true)
        t.column("last_successful_import", .datetime)
    }

    try db.create(table: "conversation") { t in
        t.primaryKey("id", .text)
        t.column("provider", .text).notNull()
        t.column("external_id", .text)
        t.column("title", .text).notNull()
        t.column("created_at", .datetime).notNull()
        t.column("updated_at", .datetime).notNull()
        t.column("model", .text)
        t.column("project_id", .text)
        t.column("workspace_path", .text)
        t.column("repository_url", .text)
        t.column("branch_name", .text)
        t.column("source_external_conversation_id", .text)
        t.column("source_external_message_id", .text)
        t.column("source_local_file_path", .text)
        t.column("source_workspace_path", .text)
        t.column("source_original_url", .text)
        t.column("source_session_id", .text)
        t.column("import_method", .text).notNull()
        t.column("is_archived_at_source", .boolean).notNull().defaults(to: false)
        t.column("raw_content_hash", .text).notNull()
    }

    try db.create(
        index: "conversation_provider_external_id",
        on: "conversation",
        columns: ["provider", "external_id"]
    )

    try db.create(table: "message") { t in
        t.primaryKey("id", .text)
        t.column("conversation_id", .text)
            .notNull()
            .references("conversation", column: "id", onDelete: .cascade)
        t.column("external_id", .text)
        t.column("parent_message_id", .text)
            .references("message", column: "id", onDelete: .setNull)
        t.column("role", .text).notNull()
        t.column("content_markdown", .text).notNull()
        t.column("created_at", .datetime).notNull()
        t.column("model", .text)
        t.column("sequence_number", .integer).notNull()
        t.column("token_prompt", .integer)
        t.column("token_completion", .integer)
        t.column("token_total", .integer)
        t.column("finish_reason", .text)
        t.column("content_hash", .text).notNull()
        t.column("raw_json", .blob)
    }

    try db.create(
        index: "message_conversation_sequence",
        on: "message",
        columns: ["conversation_id", "sequence_number"]
    )

    try db.create(table: "tool_call") { t in
        t.primaryKey("id", .text)
        t.column("message_id", .text)
            .notNull()
            .references("message", column: "id", onDelete: .cascade)
        t.column("tool_name", .text).notNull()
        t.column("arguments_json", .blob).notNull()
        t.column("result_json", .blob)
        t.column("started_at", .datetime)
        t.column("finished_at", .datetime)
        t.column("exit_code", .integer)
    }

    try db.create(table: "attachment") { t in
        t.primaryKey("id", .text)
        t.column("conversation_id", .text)
            .notNull()
            .references("conversation", column: "id", onDelete: .cascade)
        t.column("message_id", .text)
            .notNull()
            .references("message", column: "id", onDelete: .cascade)
        t.column("filename", .text).notNull()
        t.column("mime_type", .text).notNull()
        t.column("size", .integer).notNull()
        t.column("content_hash", .text).notNull()
        t.column("local_object_path", .text).notNull()
        t.column("original_source", .text).notNull()
    }

    try db.create(table: "code_artifact") { t in
        t.primaryKey("id", .text)
        t.column("conversation_id", .text)
            .notNull()
            .references("conversation", column: "id", onDelete: .cascade)
        t.column("message_id", .text)
            .notNull()
            .references("message", column: "id", onDelete: .cascade)
        t.column("repository_path", .text)
        t.column("file_path", .text).notNull()
        t.column("operation", .text).notNull()
        t.column("before_hash", .text)
        t.column("after_hash", .text)
        t.column("unified_diff", .text)
    }

    try db.create(table: "import_checkpoint") { t in
        t.column("adapter_id", .text).notNull()
        t.column("source_key", .text).notNull()
        t.column("cursor", .text)
        t.column("last_run_at", .datetime)
        t.column("last_error", .text)
        t.primaryKey(["adapter_id", "source_key"])
    }

    try db.create(table: "import_quarantine") { t in
        t.primaryKey("id", .text)
        t.column("adapter_id", .text).notNull()
        t.column("source_file", .text)
        t.column("source_line_number", .integer)
        t.column("source_offset", .integer)
        t.column("error", .text).notNull()
        t.column("raw_bytes", .blob).notNull()
        t.column("created_at", .datetime).notNull()
        t.column("retried_at", .datetime)
    }

    try db.create(
        index: "import_quarantine_adapter",
        on: "import_quarantine",
        columns: ["adapter_id"]
    )
}

/// FTS5 + denormalized dedup columns. Never edit `v1_initial` after commit.
private func migrateV2(_ db: Database) throws {
    try db.alter(table: "message") { t in
        t.add(column: "provider", .text).notNull().defaults(to: "")
        t.add(column: "external_conversation_id", .text)
        t.add(column: "conversation_title", .text).notNull().defaults(to: "")
    }

    try db.execute(
        sql: """
        UPDATE message SET
          provider = COALESCE((
            SELECT c.provider FROM conversation c WHERE c.id = message.conversation_id
          ), ''),
          external_conversation_id = (
            SELECT c.external_id FROM conversation c WHERE c.id = message.conversation_id
          ),
          conversation_title = COALESCE((
            SELECT c.title FROM conversation c WHERE c.id = message.conversation_id
          ), '')
        """
    )

    try db.create(
        index: "message_dedup_external",
        on: "message",
        columns: ["provider", "external_conversation_id", "external_id"],
        options: .unique,
        condition: Column("external_conversation_id") != nil && Column("external_id") != nil
    )

    try db.create(
        index: "message_dedup_hash",
        on: "message",
        columns: ["conversation_id", "content_hash", "sequence_number"],
        options: .unique,
        condition: Column("external_conversation_id") == nil || Column("external_id") == nil
    )

    try db.create(
        index: "conversation_dedup_external",
        on: "conversation",
        columns: ["provider", "external_id"],
        options: .unique,
        condition: Column("external_id") != nil
    )

    try db.create(virtualTable: "message_fts", using: FTS5()) { t in
        t.tokenizer = .porter(wrapping: .unicode61())
        t.synchronize(withTable: "message")
        t.column("content_markdown")
        t.column("conversation_title")
    }

    // Contentless/external-content sync: rebuild so pre-existing rows are searchable.
    try db.execute(sql: "INSERT INTO message_fts(message_fts) VALUES('rebuild')")
}

/// Replace content-synced FTS (which indexed ciphertext) with an app-managed plaintext index.
private func migrateV3(_ db: Database) throws {
    // GRDB content-sync triggers survive DROP TABLE message_fts — remove them first.
    try db.dropFTS5SynchronizationTriggers(forTable: "message_fts")
    try db.execute(sql: "DROP TABLE IF EXISTS message_fts")

    try db.create(table: "schema_meta") { t in
        t.primaryKey("key", .text)
        t.column("value", .text).notNull()
    }

    try db.create(virtualTable: "message_fts", using: FTS5()) { t in
        t.tokenizer = .porter(wrapping: .unicode61())
        t.column("message_id").notIndexed()
        t.column("content_markdown")
        t.column("conversation_title")
    }

    try db.execute(
        sql: """
        CREATE TRIGGER message_fts_ad AFTER DELETE ON message BEGIN
          DELETE FROM message_fts WHERE rowid = old.rowid;
        END
        """
    )

    try db.execute(
        sql: """
        INSERT INTO schema_meta(key, value) VALUES (?, ?)
        """,
        arguments: [MessageSearchIndex.rebuildFlagKey, "1"]
    )
}

/// Stars + user-saved filter bookmarks.
private func migrateV4(_ db: Database) throws {
    try db.create(table: "conversation_star") { t in
        t.column("conversation_id", .text)
            .primaryKey()
            .references("conversation", column: "id", onDelete: .cascade)
        t.column("created_at", .datetime).notNull()
    }

    try db.create(table: "saved_filter") { t in
        t.primaryKey("id", .text)
        t.column("name", .text).notNull()
        t.column("kind", .text).notNull()
        t.column("payload", .text).notNull().defaults(to: "")
        t.column("created_at", .datetime).notNull()
    }

    try db.create(
        index: "saved_filter_name",
        on: "saved_filter",
        columns: ["name"]
    )
}

/// Indexes for child rows looked up by parent. Without them every per-conversation
/// count/fetch (and every cascading delete) scanned the whole child table.
private func migrateV5(_ db: Database) throws {
    try db.create(index: "tool_call_message", on: "tool_call", columns: ["message_id"])
    try db.create(index: "attachment_conversation", on: "attachment", columns: ["conversation_id"])
    try db.create(index: "attachment_message", on: "attachment", columns: ["message_id"])
    try db.create(index: "code_artifact_conversation", on: "code_artifact", columns: ["conversation_id"])
    try db.create(index: "code_artifact_message", on: "code_artifact", columns: ["message_id"])
}

/// The importer's change fingerprint (mtime + size) gets its own column, so it no longer
/// overwrites the adapter-owned `cursor` that `importChanges(since:)` resumes from.
private func migrateV6(_ db: Database) throws {
    try db.alter(table: "import_checkpoint") { t in
        t.add(column: "source_fingerprint", .text)
    }
    // Rows written while the fingerprint lived in `cursor`. Only the Claude Code and Codex
    // adapters took that path, and both use the source key as their cursor.
    try db.execute(sql: """
        UPDATE import_checkpoint
        SET source_fingerprint = cursor, cursor = source_key
        WHERE cursor LIKE 'v1:%'
        """)
}
