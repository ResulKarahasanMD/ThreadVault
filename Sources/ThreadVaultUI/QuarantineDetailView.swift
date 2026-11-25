import AppKit
import SwiftUI

struct QuarantineDetailView: View {
    @Bindable var model: ThreadVaultAppModel

    var body: some View {
        Group {
            if let row = model.selectedQuarantineRow {
                VStack(alignment: .leading, spacing: 0) {
                    header(row)
                    Divider()
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            labeled("Error", row.error)
                            if let file = row.sourceFile {
                                labeled("Source", file)
                            }
                            if let line = row.sourceLineNumber {
                                labeled("Line", "\(line)")
                            }
                            if let offset = row.sourceOffset {
                                labeled("Offset", "\(offset)")
                            }
                            labeled("Created", row.createdAt.formatted())
                            labeled("Raw size", "\(row.rawByteCount) bytes")

                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("Raw preview")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Copy") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(row.rawPreview, forType: .string)
                                    }
                                    .font(.caption)
                                }
                                Text(row.rawPreview)
                                    .font(.system(.body, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                        .padding(16)
                    }
                }
            } else {
                ContentUnavailableView(
                    "Select a Quarantine Row",
                    systemImage: "exclamationmark.triangle",
                    description: Text(
                        model.quarantineRows.isEmpty
                            ? "Nothing in quarantine."
                            : "Choose a row from the list."
                    )
                )
            }
        }
        .navigationTitle(model.selectedQuarantineRow?.adapterID ?? "Quarantine")
    }

    private func header(_ row: QuarantineRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.adapterID)
                    .font(.title3.weight(.semibold))
                Text(row.error)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Button("Dismiss", role: .destructive) {
                Task { await model.dismissQuarantine(id: row.id) }
            }
            .disabled(!model.isLiveLibrary)
            .help(model.isLiveLibrary ? "Remove this quarantine row" : "Live library required")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func labeled(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .textSelection(.enabled)
        }
    }
}
