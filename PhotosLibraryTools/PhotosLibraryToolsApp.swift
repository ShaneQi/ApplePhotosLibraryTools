import SwiftUI

@main
struct PhotosLibraryToolsApp: App {
    @State private var model: LibraryModel
    @State private var server: MCPController

    init() {
        let model = LibraryModel()
        _model = State(initialValue: model)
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
                Button("Review Selected Items") { model.startReview() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(model.review != nil || model.selection.isEmpty)
            }
            InspectorCommands()
            CommandMenu("MCP Server") { MCPMenu(server: server) }
        }
    }
}
