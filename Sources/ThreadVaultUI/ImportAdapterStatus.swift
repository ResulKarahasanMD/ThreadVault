import Foundation

/// One row in the Import Center list.
public struct ImportAdapterStatus: Identifiable, Hashable, Sendable {
    public var adapterID: String
    public var displayName: String
    public var discoveredCount: Int?
    public var lastSummary: String?
    /// True when this adapter needs a user-picked export folder before discover/import.
    public var requiresExportFolder: Bool
    /// Display path of the chosen export folder, if any.
    public var exportFolderPath: String?

    public var id: String { adapterID }

    public init(
        adapterID: String,
        displayName: String,
        discoveredCount: Int? = nil,
        lastSummary: String? = nil,
        requiresExportFolder: Bool = false,
        exportFolderPath: String? = nil
    ) {
        self.adapterID = adapterID
        self.displayName = displayName
        self.discoveredCount = discoveredCount
        self.lastSummary = lastSummary
        self.requiresExportFolder = requiresExportFolder
        self.exportFolderPath = exportFolderPath
    }
}
