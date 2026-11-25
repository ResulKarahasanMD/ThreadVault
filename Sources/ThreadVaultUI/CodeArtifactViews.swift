import SwiftUI
import ThreadVaultDomain

struct CodeArtifactCard: View {
    let artifact: CodeArtifact
    @State private var expanded = true

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if let diff = artifact.unifiedDiff, !diff.isEmpty {
                UnifiedDiffView(diff: diff)
                    .padding(.top, 4)
            } else {
                Text("No unified diff stored.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: operationSymbol)
                    .foregroundStyle(operationColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(artifact.filePath)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .help(artifact.filePath)
                    Text(operationLabel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
    }

    private var operationLabel: String {
        switch artifact.operation {
        case .create: "create"
        case .modify: "modify"
        case .delete: "delete"
        case .rename: "rename"
        case .unknown(let value): value
        }
    }

    private var operationSymbol: String {
        switch artifact.operation {
        case .create: "plus.square"
        case .modify: "pencil.and.outline"
        case .delete: "minus.square"
        case .rename: "arrow.right.square"
        case .unknown: "doc.text"
        }
    }

    private var operationColor: Color {
        switch artifact.operation {
        case .create: .green
        case .modify: .accentColor
        case .delete: .red
        case .rename: .orange
        case .unknown: .secondary
        }
    }
}

struct UnifiedDiffView: View {
    let diff: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(UnifiedDiffParser.lines(in: diff).enumerated()), id: \.offset) { _, line in
                Text(line.text.isEmpty ? " " : line.text)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(foreground(for: line.kind))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(background(for: line.kind))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.primary.opacity(0.08))
        )
        .textSelection(.enabled)
    }

    private func foreground(for kind: DiffLineKind) -> Color {
        switch kind {
        case .addition: Color(red: 0.05, green: 0.45, blue: 0.18)
        case .deletion: Color(red: 0.55, green: 0.08, blue: 0.08)
        case .header, .hunk: .secondary
        case .meta: Color.secondary.opacity(0.7)
        case .context: .primary
        }
    }

    private func background(for kind: DiffLineKind) -> Color {
        switch kind {
        case .addition: Color.green.opacity(0.14)
        case .deletion: Color.red.opacity(0.12)
        case .hunk: Color.primary.opacity(0.04)
        case .header, .meta, .context: .clear
        }
    }
}
