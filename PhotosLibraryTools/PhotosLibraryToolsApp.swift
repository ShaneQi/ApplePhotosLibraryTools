import SwiftUI

@main
struct PhotosLibraryToolsApp: App {
    @State private var model = LibraryModel()

    var body: some Scene {
        Window("Photos Library Tools", id: "main") {
            ContentView(model: model)
        }
        .defaultSize(width: 1280, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Library…") { model.chooseLibrary() }
                    .keyboardShortcut("o")
                Button("Reload") { model.load() }
                    .keyboardShortcut("r")
            }
            InspectorCommands()
        }
    }
}
