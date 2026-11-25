import SwiftUI

/// Three-column archive shell: sidebar · conversation list · detail.
public struct ThreadVaultRootView: View {
    @State private var model: ThreadVaultAppModel

    public init(model: ThreadVaultAppModel = .preview()) {
        _model = State(initialValue: model)
    }

    public var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
        } content: {
            ConversationListView(model: model)
        } detail: {
            if model.selectedSidebar == .quarantine {
                QuarantineDetailView(model: model)
            } else {
                ConversationDetailView(model: model)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 900, minHeight: 560)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.showInspector.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.trailing")
                }
                .help("Toggle conversation inspector")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.showImportCenter = true
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
                .help("Open Import Center")
            }
        }
        .inspector(isPresented: $model.showInspector) {
            ConversationInspectorView(model: model)
                .inspectorColumnWidth(min: 260, ideal: 300, max: 420)
        }
        .sheet(isPresented: $model.showImportCenter) {
            ImportCenterView(model: model)
        }
        .sheet(isPresented: $model.showRawJSONSheet) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Raw JSON")
                    .font(.title2.weight(.semibold))
                ScrollView {
                    Text(model.messagesAllRawJSON.isEmpty ? "(no raw JSON on loaded messages)" : model.messagesAllRawJSON)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Spacer()
                    Button("Done") { model.showRawJSONSheet = false }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(minWidth: 520, minHeight: 360)
        }
        .overlay(alignment: .bottom) {
            if let loadError = model.loadError {
                Text(loadError)
                    .font(.caption)
                    .padding(8)
                    .background(.red.opacity(0.15), in: Capsule())
                    .padding()
            }
        }
        .onAppear {
            model.reload()
        }
    }
}

#Preview {
    ThreadVaultRootView(model: .preview())
}
