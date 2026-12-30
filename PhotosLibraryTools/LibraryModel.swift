import AppKit
import PhotosLibraryKit
import UniformTypeIdentifiers

@MainActor @Observable
final class LibraryModel {
    enum State {
        case loading
        case loaded
        case failed(any Error)
    }

    private(set) var library: PhotosLibrary
    private(set) var state = State.loading
    /// The assets to show: filtered, searched and sorted.
    private(set) var visible: [Asset] = []
    /// Changes whenever `visible` does, so the table knows to reload.
    private(set) var revision = 0
    private(set) var totalCount = 0
    var selection: Set<Asset.ID> = []

    var filter = AssetFilter.library { didSet { if filter != oldValue { refresh() } } }
    var searchText = "" { didSet { if searchText != oldValue { refresh() } } }
    var sort = AssetSortOrder.saved {
        didSet {
            guard sort != oldValue else { return }
            sort.save()
            refresh()
        }
    }

    private var assets: [Asset] = []
    private var loadTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?

    private static let pathKey = "libraryPath"

    init() {
        let saved = UserDefaults.standard.string(forKey: Self.pathKey)
        library = PhotosLibrary(url: saved.map { URL(filePath: $0, directoryHint: .isDirectory) } ?? PhotosLibrary.defaultURL)
        load()
    }

    var selectedAssets: [Asset] {
        selection.isEmpty ? [] : visible.filter { selection.contains($0.id) }
    }

    func load() {
        loadTask?.cancel()
        refreshTask?.cancel()
        state = .loading
        loadTask = Task { [library] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try library.loadAssets() }
            }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let assets):
                self.assets = assets
                totalCount = assets.count
                await update()
                if !Task.isCancelled { state = .loaded }
            case .failure(let error):
                assets = []
                totalCount = 0
                visible = []
                selection = []
                revision += 1
                state = .failed(error)
            }
        }
    }

    func chooseLibrary() {
        let panel = NSOpenPanel()
        panel.message = "Choose a Photos library"
        panel.allowedContentTypes = [UTType("com.apple.photos.library"), UTType(filenameExtension: "photoslibrary")]
            .compactMap { $0 }
        panel.directoryURL = library.url.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.standard.set(url.path(percentEncoded: false), forKey: Self.pathKey)
        library = PhotosLibrary(url: url)
        selection = []
        load()
    }

    private func refresh() {
        refreshTask?.cancel()
        refreshTask = Task { await update() }
    }

    /// Filters and sorts off the main thread, then publishes the result unless a newer change came in.
    private func update() async {
        let (assets, filter, search, sort) = (assets, filter, searchText, sort)
        let result = await Task.detached(priority: .userInitiated) {
            assets.filter { filter.includes($0) && $0.matches(search) }
                .sorted(ascending: sort.ascending, by: sort.column.sortKey)
        }.value
        guard !Task.isCancelled else { return }
        visible = result
        selection.formIntersection(result.map(\.id))
        revision += 1
    }
}

enum AssetFilter: String, CaseIterable, Identifiable {
    case library = "Library"
    case personalLibrary = "Personal Library"
    case sharedLibrary = "Shared Library"
    case everything = "Everything"
    case sharedAlbums = "Shared Albums"
    case sharedWithYou = "Shared with You"
    case hidden = "Hidden"
    case recentlyDeleted = "Recently Deleted"

    var id: Self { self }

    nonisolated func includes(_ asset: Asset) -> Bool {
        switch self {
        case .everything: true
        case .library: asset.source.isLibrary && !asset.isHidden && !asset.isTrashed
        case .personalLibrary: asset.source == .personalLibrary && !asset.isHidden && !asset.isTrashed
        case .sharedLibrary: asset.source == .sharedLibrary && !asset.isHidden && !asset.isTrashed
        case .sharedAlbums: asset.source == .sharedAlbum
        case .sharedWithYou: asset.source == .sharedWithYou
        case .hidden: asset.isHidden
        case .recentlyDeleted: asset.isTrashed
        }
    }
}

struct AssetSortOrder: Equatable, Sendable {
    var column: AssetColumn
    var ascending: Bool

    static var saved: Self {
        let defaults = UserDefaults.standard
        let column = defaults.string(forKey: "sortColumn").flatMap(AssetColumn.init) ?? .dateTaken
        return Self(column: column, ascending: defaults.bool(forKey: "sortAscending"))
    }

    func save() {
        UserDefaults.standard.set(column.rawValue, forKey: "sortColumn")
        UserDefaults.standard.set(ascending, forKey: "sortAscending")
    }
}

private extension Asset {
    /// Every word must appear somewhere in the asset's text.
    func matches(_ search: String) -> Bool {
        search.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            filename.localizedStandardContains(word)
                || title?.localizedStandardContains(word) == true
                || caption?.localizedStandardContains(word) == true
                || camera.name?.localizedStandardContains(word) == true
                || kind.rawValue.localizedStandardContains(word)
                || (albums + keywords + people).contains { $0.localizedStandardContains(word) }
        }
    }
}
