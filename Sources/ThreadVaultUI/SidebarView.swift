import SwiftUI
import ThreadVaultDomain

struct SidebarView: View {
    @Bindable var model: ThreadVaultAppModel

    var body: some View {
        List(selection: $model.selectedSidebar) {
            Section("Library") {
                sidebarRow(.all)
                bookmarkableRow(.newImports)
                bookmarkableRow(.starred)
            }

            if !model.providerCounts.isEmpty {
                Section("Providers") {
                    ForEach(model.providerCounts, id: \.0) { provider, count in
                        Label {
                            HStack {
                                Text(SidebarItem.displayName(for: provider))
                                Spacer(minLength: 8)
                                Text("\(count)")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        } icon: {
                            Image(systemName: "bubble.left.and.bubble.right")
                        }
                        .tag(SidebarItem.provider(provider))
                        .contextMenu {
                            Button("Save Filter…") {
                                model.beginSaveFilter(from: .provider(provider))
                            }
                        }
                    }
                }
            }

            if !model.projectCounts.isEmpty {
                let projectLabels = model.projectLabels
                Section("Projects") {
                    ForEach(model.projectCounts, id: \.0) { path, count in
                        Label {
                            HStack {
                                Text(projectLabels[path] ?? SidebarItem.projectDisplayName(path))
                                    .lineLimit(1)
                                    // Keep the tail visible: sibling folders often differ only at the end ("…-2").
                                    .truncationMode(.middle)
                                    .help(path.isEmpty ? "Conversations without a workspace path" : path)
                                Spacer(minLength: 8)
                                Text("\(count)")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        } icon: {
                            Image(systemName: "folder")
                        }
                        .tag(SidebarItem.project(path))
                        .contextMenu {
                            Button("Save Filter…") {
                                model.beginSaveFilter(from: .project(path))
                            }
                        }
                    }
                }
            }

            Section("Smart Collections") {
                ForEach(SmartCollection.allCases, id: \.self) { collection in
                    Label {
                        HStack {
                            Text(collection.title)
                            Spacer(minLength: 8)
                            let count = model.smartCollectionCount(collection)
                            if count > 0 {
                                Text("\(count)")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    } icon: {
                        Image(systemName: collection.systemImage)
                    }
                    .help(collection.detail)
                    .tag(SidebarItem.smartCollection(collection))
                    .contextMenu {
                        Button("Save Filter…") {
                            model.beginSaveFilter(from: .smartCollection(collection))
                        }
                    }
                }
            }

            if !model.savedFilters.isEmpty {
                Section("Saved") {
                    ForEach(model.savedFilters) { filter in
                        Label(filter.name, systemImage: "bookmark")
                            .tag(SidebarItem.savedFilter(filter.id))
                            .contextMenu {
                                Button("Delete", role: .destructive) {
                                    Task { await model.deleteSavedFilter(id: filter.id) }
                                }
                            }
                    }
                }
            }

            Section("Organize") {
                Label {
                    HStack {
                        Text(SidebarItem.quarantine.title)
                        Spacer(minLength: 8)
                        if model.quarantineCount > 0 {
                            Text("\(model.quarantineCount)")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                } icon: {
                    Image(systemName: SidebarItem.quarantine.systemImage)
                }
                .tag(SidebarItem.quarantine)
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("ThreadVault")
        .onChange(of: model.selectedSidebar) { _, newValue in
            if newValue == .quarantine {
                model.selectQuarantine(model.quarantineRows.first?.id)
            } else {
                model.selectConversation(model.filteredRows.first?.id)
            }
        }
        .sheet(isPresented: $model.showSaveFilterSheet) {
            saveFilterSheet
        }
    }

    private var saveFilterSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Save Filter")
                .font(.title2.weight(.semibold))
            Text("Bookmark the current sidebar filter under a custom name.")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Name", text: $model.saveFilterDraftName)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") {
                    model.showSaveFilterSheet = false
                }
                .keyboardShortcut(.cancelAction)
                Button("Save") {
                    Task { await model.confirmSaveFilter() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.saveFilterDraftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private func sidebarRow(_ item: SidebarItem) -> some View {
        Label(item.title, systemImage: item.systemImage)
            .tag(item)
    }

    private func bookmarkableRow(_ item: SidebarItem) -> some View {
        Label(item.title, systemImage: item.systemImage)
            .tag(item)
            .contextMenu {
                Button("Save Filter…") {
                    model.beginSaveFilter(from: item)
                }
            }
    }
}
