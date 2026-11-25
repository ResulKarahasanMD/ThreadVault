import SwiftUI
import ThreadVaultDomain

struct ConversationDetailView: View {
    @Bindable var model: ThreadVaultAppModel

    var body: some View {
        Group {
            if let row = model.selectedRow {
                VStack(spacing: 0) {
                    detailHeader(row)
                    Divider()
                    messageTimeline
                    if row.canContinue {
                        Divider()
                        if let status = model.continueStatus {
                            Text(status)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 16)
                                .padding(.top, 8)
                        }
                        ComposerBar(
                            text: $model.draftPrompt,
                            isSending: model.isContinuing,
                            onSend: { model.sendContinue() },
                            onCancel: { model.cancelContinue() }
                        )
                    }
                }
            } else {
                ContentUnavailableView(
                    "Select a Conversation",
                    systemImage: "text.bubble",
                    description: Text("Choose a thread from the list.")
                )
            }
        }
        .navigationTitle(model.selectedRow?.conversation.title ?? "Detail")
    }

    private func detailHeader(_ row: ConversationRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.conversation.title)
                    .font(.title3.weight(.semibold))
                HStack(spacing: 8) {
                    Text(SidebarItem.displayName(for: row.conversation.provider))
                    if let modelName = row.conversation.model {
                        Text("·")
                        Text(modelName)
                    }
                    if let workspace = row.conversation.workspacePath {
                        Text("·")
                        Text(URL(fileURLWithPath: workspace).lastPathComponent)
                            .help(workspace)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if row.canOpenOriginal {
                Button {
                    model.openOriginalSelected()
                } label: {
                    Label("Open Original", systemImage: "safari")
                }
                .help("Open this conversation on the provider’s site")
            }
            Button {
                model.exportSelectedMarkdown()
            } label: {
                Label("Export Markdown", systemImage: "square.and.arrow.up")
            }
            .help("Save this conversation as a Markdown file")
            if row.canContinue {
                Text(model.isContinuing ? "Streaming" : "Continue")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.quaternary, in: Capsule())
                    .help(
                        model.isContinuing
                            ? "Live continue in progress"
                            : "Composer enabled — this adapter supports continue"
                    )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var messageTimeline: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(model.messages, id: \.id) { message in
                        MessageBubbleView(
                            message: message,
                            toolCalls: model.toolCalls(for: message.id),
                            attachments: model.attachments(for: message.id),
                            codeArtifacts: model.codeArtifacts(for: message.id),
                            onOpenAttachment: { model.openAttachment($0) }
                        )
                        .id(message.id)
                    }
                }
                .padding(16)
            }
            .onChange(of: model.messages.count) { _, _ in
                if let last = model.messages.last {
                    withAnimation {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }
}

private struct SlashCommandView: View {
    let content: SlashCommandContent

    var body: some View {
        switch content {
        case .invocation(let name, let arguments):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(name)
                    .font(.system(.callout, design: .monospaced).weight(.semibold))
                if let arguments {
                    Text(arguments)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            .textSelection(.enabled)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        case .localOutput(let text):
            VStack(alignment: .leading, spacing: 4) {
                Text("Command output")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(text.isEmpty ? "(no output)" : text)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

private struct MessageBubbleView: View {
    let message: Message
    var toolCalls: [ToolCall] = []
    var attachments: [Attachment] = []
    var codeArtifacts: [CodeArtifact] = []
    var onOpenAttachment: (Attachment) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(roleLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(roleColor)
                Spacer()
                Text(message.createdAt, style: .time)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            switch message.role {
            case .thinking:
                DisclosureGroup("Thinking") {
                    Text(message.contentMarkdown)
                        .font(.callout.italic())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            case .tool:
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tool")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(message.contentMarkdown)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            default:
                if let command = SlashCommandContent.parse(message.contentMarkdown) {
                    SlashCommandView(content: command)
                } else {
                    markdownBody
                }
            }

            if !attachments.isEmpty {
                FlowAttachmentChips(attachments: attachments, onOpen: onOpenAttachment)
            }

            ForEach(toolCalls, id: \.id) { call in
                ToolCallCard(toolCall: call)
            }

            ForEach(codeArtifacts, id: \.id) { artifact in
                CodeArtifactCard(artifact: artifact)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if case .user = message.role {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.primary.opacity(0.04))
            }
        }
    }

    @ViewBuilder
    private var markdownBody: some View {
        if let attributed = try? AttributedString(
            markdown: message.contentMarkdown,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            Text(attributed)
                .textSelection(.enabled)
        } else {
            Text(message.contentMarkdown)
                .textSelection(.enabled)
        }
    }

    private var roleLabel: String {
        switch message.role {
        case .user: "You"
        case .assistant: "Assistant"
        case .system: "System"
        case .tool: "Tool"
        case .thinking: "Thinking"
        case .unknown(let value): value
        }
    }

    private var roleColor: Color {
        switch message.role {
        case .user: .primary
        case .assistant: .accentColor
        case .thinking: .secondary
        case .tool: .orange
        case .system, .unknown: .secondary
        }
    }
}

private struct FlowAttachmentChips: View {
    let attachments: [Attachment]
    var onOpen: (Attachment) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(attachments, id: \.id) { attachment in
                AttachmentChip(attachment: attachment) {
                    onOpen(attachment)
                }
            }
        }
    }
}

private struct ToolCallCard: View {
    let toolCall: ToolCall
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                labeled("Arguments", prettyJSON(toolCall.argumentsJSON))
                if let result = toolCall.resultJSON {
                    labeled("Result", prettyJSON(result))
                }
                if let code = toolCall.exitCode {
                    Text("Exit \(code)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(code == 0 ? Color.secondary : Color.orange)
                }
            }
            .padding(.top, 4)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "wrench.and.screwdriver")
                    .foregroundStyle(.secondary)
                Text(toolCall.toolName)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let code = toolCall.exitCode {
                    Text("exit \(code)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }

    private func labeled(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(body)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func prettyJSON(_ data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: pretty, encoding: .utf8)
        else {
            return String(data: data, encoding: .utf8) ?? "<\(data.count) bytes>"
        }
        return text
    }
}

struct ComposerBar: View {
    @Binding var text: String
    var isSending: Bool
    var onSend: () -> Void
    var onCancel: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("Continue this conversation…", text: $text, axis: .vertical)
                .lineLimit(1...5)
                .textFieldStyle(.plain)
                .padding(10)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                .disabled(isSending)

            if isSending {
                Button(action: onCancel) {
                    Image(systemName: "stop.circle.fill")
                        .font(.title2)
                }
                .buttonStyle(.plain)
                .help("Stop continue")
            } else {
                Button(action: onSend) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .buttonStyle(.plain)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Send continue prompt")
            }
        }
        .padding(12)
    }
}
