import PhotosLibraryKit
import SwiftUI

struct ContentView: View {
    @Bindable var model: LibraryModel
    @SceneStorage("showsInspector") private var showsInspector = true
    @AppStorage("showsGrid") private var showsGrid = false
    @AppStorage("listTileSize") private var tileSize = 160.0
    @State private var host = WindowHost()

    var body: some View {
        VStack(spacing: 0) {
            page
            EditedFileSaves(model: model)
        }
        .background(KeyMonitor(host: host, takesCommands: true) { ItemShortcuts.handle($0, for: model) })
    }

    @ViewBuilder private var page: some View {
        if let review = model.review {
            ReviewView(session: review) { ItemMenu.make(for: model) }
                .frame(minWidth: 760, minHeight: 400)
                .navigationTitle("Review")
                .navigationSubtitle("")
        } else {
            // On top of the list rather than in its place, so the list stays where it was.
            list
                .toolbar(model.viewer == nil ? .automatic : .hidden, for: .windowToolbar)
                .overlay {
                    if let viewer = model.viewer { 
                        ViewerView(session: viewer, onDownload: { model.recheckOriginals() }, onClose: { model.closeViewer() })
                            .background(RightClickMenu { ItemMenu.make(for: model) })
                    }
                }
        }
    }

    private var list: some View {
        content
            .frame(minWidth: 500, minHeight: 300)
            .inspector(isPresented: $showsInspector) {
                InspectorView(assets: model.selectedAssets, library: model.library)
                    .inspectorColumnWidth(min: 240, ideal: 300, max: 480)
            }
            .navigationTitle(model.library.url.deletingPathExtension().lastPathComponent)
            .navigationSubtitle(subtitle)
            .searchable(text: $model.searchText, prompt: "Name, album, person, keyword…")
            .toolbar {
                // First, so that the switch stays in place when these come and go.
                if showsGrid {
                    ToolbarItem {
                        Slider(value: $tileSize, in: 80...400) { Text("Tile Size") }
                            .labelsHidden()
                            .frame(width: 110)
                            .padding(.horizontal, 8)
                            .help("Tile size")
                    }
                    ToolbarItem { sortMenu }
                }
                ToolbarItem {
                    Picker("View", selection: $showsGrid) {
                        Label("List", systemImage: "list.bullet").tag(false)
                        Label("Grid", systemImage: "square.grid.2x2").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .help("Show the items as a list or a grid")
                }
                ToolbarItem {
                    Picker("Show", selection: $model.filter) {
                        ForEach(AssetFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .help("Choose which items to list")
                }
                ToolbarItem {
                    Button("Review", systemImage: "checkmark.rectangle.stack") { model.startReview() }
                        .disabled(model.selection.isEmpty)
                        .help("Choose which of the selected items to keep and which to delete")
                }
                ToolbarItem {
                    Button("Reload", systemImage: "arrow.clockwise") { model.load() }
                        .help("Read the library again")
                }
                ToolbarItem {
                    Button("Info", systemImage: "info.circle") { showsInspector.toggle() }
                        .help("Show or hide info about the selected items")
                }
            }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .failed(let error):
            failure(error)
        case .loading where model.totalCount == 0:
            ProgressView("Reading library…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loading, .loaded:
            Group {
                if showsGrid {
                    AssetGrid(assets: model.visible, revision: model.revision, library: model.library,
                              tileSize: tileSize, selection: $model.selection,
                              onOpen: { model.openViewer() },
                              onDoubleClick: { ItemAction.perform(.openInPhotos, for: model) },
                              onMenu: { ItemMenu.make(for: model) })
                } else {
                    AssetTable(assets: model.visible, revision: model.revision, library: model.library,
                               selection: $model.selection, sort: $model.sort,
                               onOpen: { model.openViewer() },
                               onDoubleClick: { ItemAction.perform(.openInPhotos, for: model) },
                               onMenu: { ItemMenu.make(for: model) })
                }
            }
            .overlay {
                if model.visible.isEmpty {
                    ContentUnavailableView("Nothing to Show", systemImage: "photo.on.rectangle",
                                           description: Text("No items match the current filter and search."))
                }
            }
        }
    }

    /// The list sorts by its column headers, which the grid doesn't have.
    private var sortMenu: some View {
        Menu("Sort", systemImage: "arrow.up.arrow.down") {
            Picker("Sort By", selection: Binding(
                get: { model.sort.column },
                set: { model.sort = AssetSortOrder(column: $0, ascending: $0.sortsAscendingFirst) })
            ) {
                ForEach(AssetColumn.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("Order", selection: $model.sort.ascending) {
                Text("Ascending").tag(true)
                Text("Descending").tag(false)
            }
            .pickerStyle(.inline)
        }
        .help("Choose how to sort the items")
    }

    private var subtitle: String {
        switch model.state {
        case .failed: return ""
        case .loading: return "Reading…"
        case .loaded:
            let shown = model.visible.count
            let count = shown == model.totalCount
                ? "\(shown.formatted()) items" : "\(shown.formatted()) of \(model.totalCount.formatted()) items"
            return model.selection.isEmpty ? count : "\(model.selection.count.formatted()) selected, \(count)"
        }
    }

    private func failure(_ error: any Error) -> some View {
        let isDenied = error as? PhotosLibrary.OpenError == .accessDenied
        return ContentUnavailableView {
            Label("Can’t Open Library", systemImage: isDenied ? "lock" : "exclamationmark.triangle")
        } description: {
            Text(error.localizedDescription)
            if isDenied {
                Text("In System Settings, allow Photos Library Tools under Privacy & Security > Full Disk Access, then try again.")
            }
        } actions: {
            if isDenied {
                Button("Open System Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                }
            }
            Button("Try Again") { model.load() }
            Button("Choose Library…") { model.chooseLibrary() }
        }
    }
}
