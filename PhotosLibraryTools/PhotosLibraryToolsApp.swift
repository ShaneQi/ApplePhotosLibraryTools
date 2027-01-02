import SwiftUI

@main
struct PhotosLibraryToolsApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model: LibraryModel
    @State private var server: MCPController
    @AppStorage("showsGrid") private var showsGrid = false

    init() {
        let model = LibraryModel()
        _model = State(initialValue: model)
        AppDelegate.model = model
        _server = State(initialValue: MCPController(model: model))
    }

    var body: some Scene {
        Window("Photos Library Tools", id: "main") {
            ContentView(model: model)
        }
        .defaultSize(width: 1280, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Library…") { model.chooseLibrary() }
                    .keyboardShortcut("o")
                    .disabled(model.review != nil)
                Button("Reload") { model.load() }
                    .keyboardShortcut("r")
                    .disabled(model.review != nil)
                Divider()
                BackupPreviewButton()
            }
            CommandGroup(before: .toolbar) {
                Picker("View Items", selection: $showsGrid) {
                    Text("As List").tag(false).keyboardShortcut("1")
                    Text("As Grid").tag(true).keyboardShortcut("2")
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .disabled(model.review != nil)
            }
            InspectorCommands()
            CommandMenu("Item") { ItemCommands(model: model) }
            CommandMenu("MCP Server") { MCPMenu(server: server) }
        }

        Window("iCloud Backup Preview", id: BackupPreviewView.windowID) {
            BackupPreviewView(library: model.library.url)
        }
        .defaultSize(width: 620, height: 780)
    }
}

private struct BackupPreviewButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("iCloud Backup Preview…") { openWindow(id: BackupPreviewView.windowID) }
    }
}

/// Receives the files when the user chooses this app under Edit With in Photos, and asks before quitting
/// stops a download.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var model: LibraryModel?

    func application(_ application: NSApplication, open urls: [URL]) {
        Self.model?.open(files: urls)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = Self.model, model.saves.contains(where: \.isRunning) else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit While Saving Files?"
        alert.informativeText = "Quitting stops the download and removes the unfinished file."
        alert.addButton(withTitle: "Keep Saving")
        alert.addButton(withTitle: "Quit")
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        Task {
            await model.cancelSaves()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
