import Foundation
import GRDB
import Testing
import ThreadVaultStorage

@Suite("MigrationTests")
struct MigrationTests {
    @Test("fresh database migrates to latest")
    func migrateFreshToHead() throws {
        let paths = try AppSupportPaths.temporary()
        defer { try? FileManager.default.removeItem(at: paths.rootDirectory) }

        let db = try AppDatabase.open(paths: paths)
        let applied = try db.dbPool.read { database in
            try String.fetchAll(
                database,
                sql: "SELECT identifier FROM grdb_migrations ORDER BY identifier"
            )
        }
        #expect(applied == ["v1_initial", "v2_fts_cas_dedup", "v3_plaintext_fts", "v4_stars_saved_filters", "v5_child_row_indexes"])
        #expect(applied.last == AppMigrations.latestMigrationIdentifier)

        let tables = try db.dbPool.read { database -> Set<String> in
            let rows = try String.fetchAll(
                database,
                sql: """
                SELECT name FROM sqlite_master
                WHERE type IN ('table', 'view')
                  AND name NOT LIKE 'sqlite_%'
                  AND name NOT LIKE 'grdb_%'
                """
            )
            return Set(rows)
        }

        let expected: Set<String> = [
            "provider_account",
            "conversation",
            "message",
            "message_fts",
            "schema_meta",
            "tool_call",
            "attachment",
            "code_artifact",
            "import_checkpoint",
            "import_quarantine",
            "conversation_star",
            "saved_filter",
        ]
        #expect(expected.isSubset(of: tables))
        #expect(ThreadVaultStorage.schemaVersion == 5)
    }

    @Test("v1 fixture migrates to head")
    func migrateV1FixtureToHead() throws {
        let paths = try AppSupportPaths.temporary()
        defer { try? FileManager.default.removeItem(at: paths.rootDirectory) }

        try FileManager.default.createDirectory(at: paths.rootDirectory, withIntermediateDirectories: true)
        let pool = try DatabasePool(path: paths.databaseURL.path)
        try AppMigrations.v1OnlyMigrator.migrate(pool)

        let before = try pool.read { db in
            try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations ORDER BY identifier")
        }
        #expect(before == ["v1_initial"])

        // Re-open through AppDatabase — applies v2+v3 on top of the v1 fixture.
        let db = try AppDatabase.open(paths: paths)
        let after = try db.dbPool.read { database in
            try String.fetchAll(
                database,
                sql: "SELECT identifier FROM grdb_migrations ORDER BY identifier"
            )
        }
        #expect(after == ["v1_initial", "v2_fts_cas_dedup", "v3_plaintext_fts", "v4_stars_saved_filters", "v5_child_row_indexes"])

        let hasFTS = try db.dbPool.read { database in
            try Bool.fetchOne(
                database,
                sql: """
                SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'message_fts'
                """
            ) != nil
        }
        #expect(hasFTS)
    }

    @Test("migrator is idempotent on second open")
    func migrateTwice() throws {
        let paths = try AppSupportPaths.temporary()
        defer { try? FileManager.default.removeItem(at: paths.rootDirectory) }

        _ = try AppDatabase.open(paths: paths)
        let again = try AppDatabase.open(paths: paths)
        let count = try again.dbPool.read { database in
            try Int.fetchOne(database, sql: "SELECT COUNT(*) FROM grdb_migrations")
        }
        #expect(count == 5)
    }

    @Test("per-conversation tool call lookup uses the message_id index, not a table scan")
    func toolCallLookupUsesIndex() throws {
        let paths = try AppSupportPaths.temporary()
        defer { try? FileManager.default.removeItem(at: paths.rootDirectory) }

        let db = try AppDatabase.open(paths: paths)
        let plan = try db.dbPool.read { database in
            try Row.fetchAll(
                database,
                sql: """
                EXPLAIN QUERY PLAN
                SELECT COUNT(*) FROM tool_call t
                INNER JOIN message m ON m.id = t.message_id
                WHERE m.conversation_id = ?
                """,
                arguments: ["x"]
            ).map { $0["detail"] as String }
        }
        #expect(plan.contains { $0.contains("tool_call_message") })
        #expect(!plan.contains { $0.hasPrefix("SCAN") })
    }
}
