import Foundation

/// Renders a conversation + messages as portable Markdown (no I/O).
public enum MarkdownExporter {
    public static func render(
        conversation: Conversation,
        messages: [Message],
        now: Date = Date()
    ) -> String {
        var lines: [String] = []
        lines.append("# \(escapeHeading(conversation.title))")
        lines.append("")
        lines.append("- Provider: \(conversation.provider.description)")
        if let model = conversation.model, !model.isEmpty {
            lines.append("- Model: \(model)")
        }
        if let externalID = conversation.externalID, !externalID.isEmpty {
            lines.append("- External ID: \(externalID)")
        }
        if let workspace = conversation.workspacePath, !workspace.isEmpty {
            lines.append("- Workspace: \(workspace)")
        }
        lines.append("- Created: \(iso8601(conversation.createdAt))")
        lines.append("- Updated: \(iso8601(conversation.updatedAt))")
        lines.append("- Import: \(conversation.importMethod.rawValue)")
        lines.append("- Exported: \(iso8601(now))")
        lines.append("")
        lines.append("---")
        lines.append("")

        let ordered = messages.sorted { lhs, rhs in
            if lhs.sequenceNumber != rhs.sequenceNumber {
                return lhs.sequenceNumber < rhs.sequenceNumber
            }
            return lhs.createdAt < rhs.createdAt
        }

        for message in ordered {
            lines.append("## \(roleHeading(message.role))")
            lines.append("")
            lines.append("- Time: \(iso8601(message.createdAt))")
            if let model = message.model, !model.isEmpty {
                lines.append("- Model: \(model)")
            }
            lines.append("")
            let body = message.contentMarkdown.trimmingCharacters(in: .whitespacesAndNewlines)
            if body.isEmpty {
                lines.append("_(empty)_")
            } else {
                lines.append(body)
            }
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }

    public static func suggestedFilename(for conversation: Conversation) -> String {
        let base = sanitizeFilename(conversation.title)
        let clipped = base.isEmpty ? "conversation" : String(base.prefix(48))
        let id = conversation.id.rawValue.uuidString.prefix(8)
        return "\(clipped)-\(id).md"
    }

    // MARK: - Private

    private static func roleHeading(_ role: MessageRole) -> String {
        switch role {
        case .user: "User"
        case .assistant: "Assistant"
        case .system: "System"
        case .tool: "Tool"
        case .thinking: "Thinking"
        case .unknown(let value): value.capitalized
        }
    }

    private static func iso8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func escapeHeading(_ title: String) -> String {
        title
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sanitizeFilename(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let scalars = trimmed.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let collapsed = String(scalars)
            .replacingOccurrences(of: " +", with: "-", options: .regularExpression)
            .replacingOccurrences(of: "-+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return collapsed.lowercased()
    }
}
