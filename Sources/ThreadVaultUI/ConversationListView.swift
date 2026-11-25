import SwiftUI
import ThreadVaultDomain

struct ConversationListView: View {
    @Bindable var model: ThreadVaultAppModel

    var body: some View {
        Group {
            switch model.selectedSidebar {
            case .quarantine:
                QuarantineListView(model: model)
            default:
                conversationList
            }
        }
        .navigationTitle(model.title(for: model.selectedSidebar))
    }

    private var conversationList: some View {
        VStack(spacing: 0) {
            TextField("Search messages…", text: Binding(
                get: { model.searchText },
                set: { newValue in
                    model.searchText = newValue
                    Task { await model.applySearchText(newValue) }
                }
            ))
            .textFieldStyle(.roundedBorder)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            List(selection: Binding(
                get: { model.selectedConversationID },
                set: { model.selectConversation($0) }
            )) {
                ForEach(model.filteredRows) { row in
                    ConversationListRow(
                        row: row,
                        isStarred: model.starredIDs.contains(row.id)
                    )
                    .tag(row.id)
                    .contextMenu {
                        Button(model.starredIDs.contains(row.id) ? "Unstar" : "Star") {
                            model.toggleStar(row.id)
                        }
                    }
                }
            }
            .overlay {
                if model.filteredRows.isEmpty {
                    ContentUnavailableView(
                        "No Conversations",
                        systemImage: "bubble.left.and.bubble.right",
                        description: Text(
                            model.searchMatchedConversationIDs != nil
                                ? "No search matches."
                                : "Import sources or switch sidebar filter."
                        )
                    )
                }
            }
        }
    }
}

private struct ConversationListRow: View {
    let row: ConversationRow
    let isStarred: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(row.conversation.title)
                    .font(.headline)
                    .lineLimit(1)
                if isStarred {
                    Image(systemName: "star.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if row.canContinue {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .help("Continue available")
                }
                if row.canOpenOriginal {
                    Image(systemName: "safari")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .help("Open original available")
                }
                if row.toolCallCount > 0 {
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .help("\(row.toolCallCount) tool call(s)")
                }
                if row.attachmentCount > 0 {
                    Image(systemName: "paperclip")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .help("\(row.attachmentCount) attachment(s)")
                }
                if row.codeArtifactCount > 0 {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .help("\(row.codeArtifactCount) code artifact(s)")
                }
            }
            HStack(spacing: 8) {
                Text(SidebarItem.displayName(for: row.conversation.provider))
                if let model = row.conversation.model {
                    Text("·")
                    Text(model)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(row.conversation.updatedAt, style: .relative)
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                if let workspace = row.conversation.workspacePath {
                    Text(workspace)
                        .lineLimit(1)
                        .help(workspace)
                }
                Spacer(minLength: 4)
                Text("\(row.messageCount)")
                    .monospacedDigit()
                Text(row.messageCount == 1 ? "msg" : "msgs")
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }
}
