import Foundation
import GRDB
import ThreadVaultCrypto

/// Fetch / dismiss helpers for `import_quarantine` (raw bytes sealed at rest).
public enum QuarantineStore {
    public static func fetchAll(db: Database, crypto: VaultCryptoBox) throws -> [ImportQuarantineRecord] {
        let sealed = try ImportQuarantineRecord
            .order(Column("created_at").desc)
            .fetchAll(db)
        return try sealed.map { try $0.opened(using: crypto) }
    }

    public static func fetch(id: String, db: Database, crypto: VaultCryptoBox) throws -> ImportQuarantineRecord? {
        guard let sealed = try ImportQuarantineRecord.fetchOne(db, key: id) else { return nil }
        return try sealed.opened(using: crypto)
    }

    public static func delete(id: String, db: Database) throws {
        _ = try ImportQuarantineRecord.deleteOne(db, key: id)
    }

    public static func count(db: Database) throws -> Int {
        try ImportQuarantineRecord.fetchCount(db)
    }

    /// UTF-8 when possible; otherwise hex. For local UI/CLI display only — do not log.
    public static func preview(of data: Data, limit: Int = 4_096) -> String {
        let slice = data.prefix(limit)
        if let text = String(data: slice, encoding: .utf8) {
            let suffix = data.count > limit ? "\n… (\(data.count - limit) more bytes)" : ""
            return text + suffix
        }
        let hex = slice.map { String(format: "%02x", $0) }.joined(separator: " ")
        let suffix = data.count > limit ? " … (\(data.count - limit) more bytes)" : ""
        return "<binary \(data.count) bytes>\n\(hex)\(suffix)"
    }
}
