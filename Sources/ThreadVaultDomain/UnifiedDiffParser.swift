import Foundation

/// Classification of a single unified-diff line for colored rendering.
public enum DiffLineKind: Hashable, Sendable {
    case header
    case hunk
    case addition
    case deletion
    case context
    case meta
}

/// Pure unified-diff line classifier (no I/O, no SwiftUI).
public enum UnifiedDiffParser {
    public static func lines(in diff: String) -> [(text: String, kind: DiffLineKind)] {
        diff.split(separator: "\n", omittingEmptySubsequences: false).map { raw in
            let line = String(raw)
            if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ") {
                return (line, .header)
            }
            if line.hasPrefix("@@") {
                return (line, .hunk)
            }
            if line.hasPrefix("+") {
                return (line, .addition)
            }
            if line.hasPrefix("-") {
                return (line, .deletion)
            }
            if line.hasPrefix("\\") { // "\ No newline at end of file"
                return (line, .meta)
            }
            return (line, .context)
        }
    }
}
