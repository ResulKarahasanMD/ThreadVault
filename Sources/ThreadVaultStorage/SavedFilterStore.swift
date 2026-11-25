import Foundation
import GRDB

public struct SavedFilterRecord: Codable, FetchableRecord, PersistableRecord, Sendable, Hashable {
    public static let databaseTableName = "saved_filter"

    public var id: String
    public var name: String
    /// `smartCollection` | `provider` | `project` | `starred` | `newImports`
    public var kind: String
    public var payload: String
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        name: String,
        kind: String,
        payload: String = "",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.payload = payload
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case kind
        case payload
        case createdAt = "created_at"
    }
}

public enum SavedFilterStore {
    public static func fetchAll(db: Database) throws -> [SavedFilterRecord] {
        try SavedFilterRecord
            .order(Column("created_at").asc)
            .fetchAll(db)
    }

    public static func insert(_ record: SavedFilterRecord, db: Database) throws {
        try record.insert(db)
    }

    public static func delete(id: String, db: Database) throws {
        _ = try SavedFilterRecord.deleteOne(db, key: id)
    }
}
