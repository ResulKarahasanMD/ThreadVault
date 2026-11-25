import Foundation
import ThreadVaultStorage

/// One quarantined import row for the middle/detail columns.
public struct QuarantineRow: Identifiable, Hashable, Sendable {
    public var id: String
    public var adapterID: String
    public var sourceFile: String?
    public var sourceLineNumber: Int?
    public var sourceOffset: Int?
    public var error: String
    public var rawPreview: String
    public var rawByteCount: Int
    public var createdAt: Date

    public init(
        id: String,
        adapterID: String,
        sourceFile: String? = nil,
        sourceLineNumber: Int? = nil,
        sourceOffset: Int? = nil,
        error: String,
        rawPreview: String,
        rawByteCount: Int,
        createdAt: Date
    ) {
        self.id = id
        self.adapterID = adapterID
        self.sourceFile = sourceFile
        self.sourceLineNumber = sourceLineNumber
        self.sourceOffset = sourceOffset
        self.error = error
        self.rawPreview = rawPreview
        self.rawByteCount = rawByteCount
        self.createdAt = createdAt
    }

    public static func from(_ record: ImportQuarantineRecord, previewLimit: Int = 4_096) -> QuarantineRow {
        QuarantineRow(
            id: record.id,
            adapterID: record.adapterID,
            sourceFile: record.sourceFile,
            sourceLineNumber: record.sourceLineNumber,
            sourceOffset: record.sourceOffset,
            error: record.error,
            rawPreview: QuarantineStore.preview(of: record.rawBytes, limit: previewLimit),
            rawByteCount: record.rawBytes.count,
            createdAt: record.createdAt
        )
    }
}
