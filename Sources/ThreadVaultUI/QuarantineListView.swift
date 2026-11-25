import SwiftUI

struct QuarantineListView: View {
    @Bindable var model: ThreadVaultAppModel

    var body: some View {
        Group {
            if model.quarantineRows.isEmpty {
                ContentUnavailableView(
                    "Quarantine",
                    systemImage: "exclamationmark.triangle",
                    description: Text("No quarantined import rows.")
                )
            } else {
                List(selection: Binding(
                    get: { model.selectedQuarantineID },
                    set: { model.selectQuarantine($0) }
                )) {
                    ForEach(model.quarantineRows) { row in
                        QuarantineListRow(row: row)
                            .tag(row.id)
                            .contextMenu {
                                Button("Dismiss", role: .destructive) {
                                    Task { await model.dismissQuarantine(id: row.id) }
                                }
                            }
                    }
                }
            }
        }
        .navigationTitle("Quarantine")
    }
}

private struct QuarantineListRow: View {
    let row: QuarantineRow

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(row.adapterID)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(row.createdAt, style: .relative)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(row.error)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .lineLimit(2)
            HStack(spacing: 8) {
                if let file = row.sourceFile {
                    Text(URL(fileURLWithPath: file).lastPathComponent)
                        .lineLimit(1)
                        .help(file)
                }
                if let line = row.sourceLineNumber {
                    Text("line \(line)")
                        .monospacedDigit()
                }
                Spacer(minLength: 4)
                Text("\(row.rawByteCount) B")
                    .monospacedDigit()
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }
}
