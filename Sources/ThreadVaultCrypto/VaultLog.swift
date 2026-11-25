import Foundation
import OSLog

/// Central logging surface — never interpolate message bodies or raw JSON.
public enum VaultLog {
    public static let subsystem = "local.threadvault"

    public static let storage = Logger(subsystem: subsystem, category: "Storage")
    public static let importPipeline = Logger(subsystem: subsystem, category: "Import")
    public static let crypto = Logger(subsystem: subsystem, category: "Crypto")
    public static let process = Logger(subsystem: subsystem, category: "Process")
    public static let ui = Logger(subsystem: subsystem, category: "UI")

    /// Safe summary for errors that might wrap provider payloads.
    public static func safeErrorDescription(_ error: Error) -> String {
        let typeName = String(describing: type(of: error))
        let clipped = String(String(describing: error).prefix(80))
        return "\(typeName).\(clipped)"
    }
}
