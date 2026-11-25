import AppKit
import SwiftUI
import ThreadVaultDomain

struct ConversationInspectorView: View {
    @Bindable var model: ThreadVaultAppModel

    var body: some View {
        Group {
            if let row = model.selectedRow {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        section("Source") {
                            labeled("Provider", SidebarItem.displayName(for: row.conversation.provider))
                            if let modelName = row.conversation.model {
                                labeled("Model", modelName)
                            }
                            labeled("Import", row.conversation.importMethod.rawValue)
                            if let external = row.conversation.externalID {
                                labeled("External ID", external)
                            }
                            if let session = row.conversation.sourceLocator.sessionID {
                                labeled("Session", session)
                            }
                            if let path = row.conversation.sourceLocator.localFilePath {
                                labeled("Source file", path)
                            }
                            if let url = row.conversation.sourceLocator.originalURL {
                                labeled("Original URL", url.absoluteString)
                            }
                        }

                        section("Workspace") {
                            if let workspace = row.conversation.workspacePath {
                                labeled("Workspace", workspace)
                            }
                            if let repo = row.conversation.repositoryURL {
                                labeled("Repository", repo.absoluteString)
                            }
                            if let branch = row.conversation.branchName {
                                labeled("Branch", branch)
                            }
                            if row.conversation.workspacePath == nil,
                               row.conversation.repositoryURL == nil,
                               row.conversation.branchName == nil
                            {
                                Text("No workspace metadata")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }

                        section("Timeline") {
                            labeled("Created", row.conversation.createdAt.formatted())
                            labeled("Updated", row.conversation.updatedAt.formatted())
                            labeled("Messages", "\(row.messageCount)")
                            labeled("Tool calls", "\(row.toolCallCount)")
                            labeled("Attachments", "\(row.attachmentCount)")
                            labeled("Code artifacts", "\(row.codeArtifactCount)")
                            if let tokens = model.selectedTokenTotals {
                                labeled(
                                    "Tokens",
                                    "prompt \(tokens.prompt) · completion \(tokens.completion) · total \(tokens.total)"
                                )
                            }
                        }

                        if !model.conversationAttachments.isEmpty {
                            section("Attachments") {
                                ForEach(model.conversationAttachments, id: \.id) { attachment in
                                    AttachmentChip(attachment: attachment) {
                                        model.openAttachment(attachment)
                                    }
                                }
                            }
                        }

                        section("Raw") {
                            Button("Show Raw JSON…") {
                                model.showRawJSONSheet = true
                            }
                            .disabled(model.messagesAllRawJSON.isEmpty)
                            Text(row.conversation.id.rawValue.uuidString)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(16)
                }
            } else {
                ContentUnavailableView(
                    "Inspector",
                    systemImage: "sidebar.trailing",
                    description: Text("Select a conversation to inspect metadata.")
                )
            }
        }
        .navigationTitle("Inspector")
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func labeled(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Text(value)
                .font(.callout)
                .textSelection(.enabled)
        }
    }
}

struct AttachmentChip: View {
    let attachment: Attachment
    var onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 6) {
                Image(systemName: "paperclip")
                Text(attachment.filename)
                    .lineLimit(1)
                Text(byteCount)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.quaternary.opacity(0.6), in: Capsule())
        }
        .buttonStyle(.plain)
        .help(attachment.localObjectPath)
    }

    private var byteCount: String {
        ByteCountFormatter.string(fromByteCount: attachment.size, countStyle: .file)
    }
}
