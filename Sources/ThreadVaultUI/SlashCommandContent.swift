import Foundation

/// Claude Code stores slash-command invocations and their local output as tagged text
/// (`<command-name>/x</command-name>…`, `<local-command-stdout>…`). The timeline shows
/// them as commands instead of raw tags; the stored message is left untouched.
public enum SlashCommandContent: Equatable, Sendable {
    case invocation(name: String, arguments: String?)
    case localOutput(String)

    /// Returns nil unless the whole message is command markup, so prose that merely
    /// mentions a tag is rendered as written.
    public static func parse(_ content: String) -> SlashCommandContent? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)

        let output = #/<local-command-stdout>(.*)</local-command-stdout>/#.dotMatchesNewlines()
        if let match = trimmed.wholeMatch(of: output) {
            let text = String(match.1).replacing(#/\x{1B}\[[0-9;]*[A-Za-z]/#, with: "")
            return .localOutput(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        let block = #/<(command-name|command-message|command-args)>(.*?)</\1>\s*/#.dotMatchesNewlines()
        var fields: [String: String] = [:]
        var rest = trimmed[...]
        while !rest.isEmpty {
            guard let match = rest.prefixMatch(of: block) else { return nil }
            fields[String(match.1)] = String(match.2).trimmingCharacters(in: .whitespacesAndNewlines)
            rest = rest[match.range.upperBound...]
        }
        guard let name = fields["command-name"], !name.isEmpty else { return nil }
        let arguments = fields["command-args"].flatMap { $0.isEmpty ? nil : $0 }
        return .invocation(name: name.hasPrefix("/") ? name : "/" + name, arguments: arguments)
    }
}
