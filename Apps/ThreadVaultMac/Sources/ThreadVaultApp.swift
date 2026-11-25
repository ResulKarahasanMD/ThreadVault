import SwiftUI
import ThreadVaultUI

@main
struct ThreadVaultApp: App {
    @State private var model = ThreadVaultAppModel.openDefault()

    var body: some Scene {
        WindowGroup {
            ThreadVaultRootView(model: model)
        }
        .defaultSize(width: 1100, height: 720)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Import Center…") {
                    model.showImportCenter = true
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            }
        }
    }
}
