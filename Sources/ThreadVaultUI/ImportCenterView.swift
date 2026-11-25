import SwiftUI

/// Minimal Import Center: list bulk-import adapters, discover counts, run import.
struct ImportCenterView: View {
    @Bindable var model: ThreadVaultAppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if !model.isLiveLibrary {
                ContentUnavailableView(
                    "Preview Library",
                    systemImage: "internaldrive",
                    description: Text("Open the live Application Support database to import sessions.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.importAdapters.isEmpty {
                ContentUnavailableView(
                    "No Importers",
                    systemImage: "square.and.arrow.down",
                    description: Text("No adapters advertise bulk import.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(model.importAdapters) { status in
                        adapterRow(status)
                    }
                }
                .listStyle(.inset)
            }
            Divider()
            footer
        }
        .frame(minWidth: 520, minHeight: 400)
        .task {
            await model.refreshImportDiscoveries()
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Import Center")
                    .font(.title2.weight(.semibold))
                Text("Discover local sessions and export archives, then import into ThreadVault.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Refresh") {
                Task { await model.refreshImportDiscoveries() }
            }
            .disabled(model.isImporting || !model.isLiveLibrary)
        }
        .padding(16)
    }

    private func adapterRow(_ status: ImportAdapterStatus) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(status.displayName)
                    .font(.headline)
                if status.requiresExportFolder {
                    if let path = status.exportFolderPath {
                        Text(path)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else {
                        Text("Choose an export folder or .zip")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                if let count = status.discoveredCount {
                    Text(count == 1 ? "1 source found" : "\(count) sources found")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if status.requiresExportFolder, status.exportFolderPath == nil {
                    Text("Waiting for folder")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                } else {
                    Text("Not scanned yet")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                if let summary = status.lastSummary {
                    Text(summary)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if status.requiresExportFolder {
                Button("Choose…") {
                    model.chooseExportFolder(for: status.adapterID)
                }
                .disabled(model.isImporting || !model.isLiveLibrary)
                .controlSize(.small)
            }
            Button("Import") {
                Task { await model.runImport(adapterID: status.adapterID) }
            }
            .disabled(
                model.isImporting
                    || !model.isLiveLibrary
                    || (status.requiresExportFolder && status.exportFolderPath == nil)
            )
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }

    private var footer: some View {
        HStack {
            if model.isImporting {
                ProgressView()
                    .controlSize(.small)
                Text("Importing…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let note = model.importBanner {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            Button("Import All Local") {
                Task { await model.runImportAllLocal() }
            }
            .disabled(model.isImporting || !model.isLiveLibrary)
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(16)
    }
}
