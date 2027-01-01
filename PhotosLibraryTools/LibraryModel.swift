import AppKit
import LibraryMCP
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
    /// Set while in review mode.
    private(set) var review: ReviewSession?
    /// Set while one item fills the window.
    private(set) var viewer: ViewerSession?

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
        // Photos may have downloaded or removed some while the user was there.
        Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification).map({ _ in }) {
                self?.recheckOriginals()
            }
        }
    }

    var selectedAssets: [Asset] {
        selection.isEmpty ? [] : visible.filter { selection.contains($0.id) }
    }

    /// What the item menus act on: the item that fills the window, the current one in a review, or else the
    /// selected ones.
    var itemsInUse: [Asset] {
        // Read so that the menu bar looks for files again when this changes.
        _ = filesRevision
        if let review { return [review.current] }
        if let viewer { return [viewer.current] }
        return selectedAssets
    }

    /// Changes when files may have been downloaded or removed.
    private var filesRevision = 0

    /// Starts review mode with the selected items, in the order they are listed.
    func startReview() { startReview(selectedAssets) }

    private func startReview(_ selected: [Asset]) {
        let assets = selected.filter(\.isReviewable)
        guard review == nil, !assets.isEmpty else { return NSSound.beep() }
        viewer = nil
        review = ReviewSession(assets: assets, skippedCount: selected.count - assets.count, library: library) { [weak self] end in
            self?.review = nil
            if case .finished(didDelete: true) = end { self?.load() } else { self?.recheckOriginals() }
            self?.reviewSentItems()
        }
    }

    // MARK: - Items sent from Photos

    /// Sent with Edit With in Photos, and not in a review yet.
    private var sentItems: [EditWithFile] = []
    /// Whether the library was read again to look for them. They may be newer than the list.
    private var didReloadForSentItems = false

    /// Reviews the items that Photos made these files for. The files themselves aren't used. Photos may send
    /// the items in several parts, which all go into one review.
    func open(files: [URL]) {
        let sent = files.compactMap(EditWithFile.init)
        guard !sent.isEmpty else {
            tell("Only Items from Photos Can Be Opened", "In Photos, select items and choose Image > Edit With > Photos Library Tools to review them.")
            return
        }
        sentItems += sent
        didReloadForSentItems = false
        reviewSentItems()
    }

    /// Does nothing while the list is being read or a review of another library is on. This is called again after.
    private func reviewSentItems() {
        guard let url = sentItems.first?.libraryURL else { return }
        if url.resolvingSymlinksInPath().path != library.url.resolvingSymlinksInPath().path {
            if review == nil { open(url) }
            return
        }
        guard case .loaded = state, review?.isDeleting != true else {
            if case .failed = state { sentItems = [] } // The window shows why.
            return
        }
        let ids = Set(sentItems.map(\.assetID))
        let found = assets.filter { ids.contains($0.id) }.sorted(ascending: sort.ascending, by: sort.column.sortKey)
        if found.count < ids.count, !didReloadForSentItems {
            didReloadForSentItems = true
            return load()
        }
        sentItems = []
        let reviewable = found.filter(\.isReviewable)
        if let review {
            review.add(reviewable, skippedCount: ids.count - reviewable.count)
        } else if reviewable.isEmpty {
            tell("Nothing to Review", "The items from Photos aren’t in your library, or are deleted already.")
        } else {
            startReview(found)
        }
    }

    private func tell(_ title: String, _ text: String) {
        let host = WindowHost()
        host.window = NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
        Task { await host.ask(title, text, buttons: [.init(title: "OK")]) }
    }

    /// Fills the window with the selected item. The arrow keys then go through the whole list, or through
    /// the selected items if there are several.
    func openViewer() {
        guard review == nil, viewer == nil else { return }
        let selected = selectedAssets
        guard let first = selected.first else { return }
        if selected.count > 1 {
            viewer = ViewerSession(assets: selected, index: 0, library: library)
        } else if let index = visible.firstIndex(where: { $0.id == first.id }) {
            viewer = ViewerSession(assets: visible, index: index, library: library) { [weak self] in self?.selection = [$0.id] }
        }
    }

    // MARK: - Saving files

    /// Files being saved, and the ones that ended until the user dismisses them.
    private(set) var saves: [FileSave] = []

    /// Asks where to, then saves the files there, downloading them if needed.
    func saveFiles(_ version: SystemPhotos.FileVersion, of assets: [Asset]) {
        guard let first = assets.first else { return }
        let panel = NSOpenPanel()
        panel.message = assets.count == 1 ? "Choose a folder to save the \(version.name) of \(first.filename) in"
            : "Choose a folder to save the \(version.name)s of \(assets.count.formatted()) items in"
        panel.prompt = "Save"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task { [library] in
            guard await hasSpace(toSave: version, of: assets, from: library, in: folder) else { return }
            let save = FileSave(assets: assets, version: version)
            saves.append(save)
            save.start(from: library, to: folder) { wasCancelled in
                if wasCancelled { self.saves.removeAll { $0 === save } }
                // Photos may have kept what it downloaded.
                self.recheckOriginals()
            }
        }
    }

    /// Asks whether to go on if the disk may get full. Only the size of originals is known before the download.
    private func hasSpace(toSave version: SystemPhotos.FileVersion, of assets: [Asset], from library: PhotosLibrary,
                          in folder: URL) async -> Bool {
        // Photos downloads into its library first, and may keep that copy.
        let (size, download) = await Task.detached(priority: .userInitiated) {
            assets.reduce(into: (Int64(0), Int64(0))) { sum, asset in
                let size = Int64(asset.fileSize ?? 0)
                let isHere = version == .original ? library.originalURLs(for: asset) != nil : library.editedURL(for: asset) != nil
                sum.0 += size
                if !isHere { sum.1 += size }
            }
        }.value
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeIdentifierKey]
        func volume(_ url: URL) -> (free: Int64, id: NSObject?)? {
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            // The first is 0 on disks that don't support it.
            let free = max(values.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values.volumeAvailableCapacity ?? 0))
            return (free, values.volumeIdentifier as? NSObject)
        }
        guard let target = volume(folder), let source = volume(library.url) else { return true }
        let isSame = target.id == source.id
        let margin: Int64 = 5_000_000_000
        if target.free - size - (isSame ? download : 0) > margin, isSame || download == 0 || source.free - download > margin { return true }
        let host = WindowHost()
        host.window = NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
        let needed = (size + (isSame ? download : 0)).formatted(.byteCount(style: .file))
        let text = "Saving may need about \(needed)\(version == .edited ? ", going by the size of the original" : "")."
            + (download > 0 ? " Photos first downloads files into its library, and may keep those copies." : "")
        return await host.ask("The Disk May Get Full", text, buttons: [.init(title: "Cancel", isCancel: true), .init(title: "Save Anyway")]) == 1
    }

    /// Stops it if it is still running.
    func remove(_ save: FileSave) {
        if save.isRunning { Task { await save.cancel() } } else { saves.removeAll { $0 === save } }
    }

    /// Stops all, and returns once their unfinished files are gone.
    func cancelSaves() async {
        for save in saves where save.isRunning { await save.cancel() }
    }

    // MARK: - Deleting

    private(set) var isDeleting = false

    /// Moves items to Recently Deleted. macOS always asks first. This asks too when there is more to know.
    func delete(_ items: [Asset]) {
        let deletable = items.filter(\.isReviewable)
        let host = WindowHost()
        host.window = NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
        guard review == nil, !isDeleting, !isReverting, !deletable.isEmpty, host.window?.attachedSheet == nil else { return NSSound.beep() }
        isDeleting = true
        Task { [library] in
            defer { isDeleting = false }
            let shared = deletable.count { $0.source == .sharedLibrary }
            var notes: [String] = []
            if shared > 0 { notes.append("In the Shared Library: \(shared). Deleting removes them for everyone in it.") }
            if deletable.count < items.count {
                notes.append("Left out: \(items.count - deletable.count), already deleted or not in your library.")
            }
            if !notes.isEmpty {
                let title = deletable.count == 1 ? "Delete 1 Item?" : "Delete \(deletable.count.formatted()) Items?"
                let choice = await host.ask(title, notes.joined(separator: "\n\n"), buttons: [
                    .init(title: "Delete", isDestructive: true), .init(title: "Cancel", isCancel: true),
                ])
                guard choice == 0 else { return }
            }
            do {
                guard case .deleted(let skipped) = try await SystemPhotos.delete(deletable, from: library) else { return }
                let deleted = Set(deletable.map(\.id)).subtracting(skipped.map(\.id))
                if !deleted.isEmpty, library.url == self.library.url { didDelete(deleted) }
                if !skipped.isEmpty {
                    let names = skipped.prefix(5).map(\.filename).joined(separator: ", ")
                    await host.ask(skipped.count == 1 ? "1 Item Wasn’t Deleted" : "\(skipped.count) Items Weren’t Deleted",
                                   "Photos doesn’t let this app delete \(names)\(skipped.count > 5 ? " and others" : "").",
                                   buttons: [.init(title: "OK")])
                }
            } catch {
                await host.ask("Can’t Delete", "\(error.localizedDescription) Nothing was deleted.", buttons: [.init(title: "OK")])
            }
        }
    }

    // MARK: - Reverting

    private(set) var isReverting = false

    /// Removes the edits of items. Always asks first, as Photos can't undo it.
    func revert(_ items: [Asset]) {
        let revertable = items.filter(\.isRevertable)
        let host = WindowHost()
        host.window = NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeMain }
        guard review == nil, viewer == nil, !isDeleting, !isReverting, !revertable.isEmpty,
              host.window?.attachedSheet == nil else { return NSSound.beep() }
        isReverting = true
        Task { [library] in
            defer { isReverting = false }
            let title = revertable.count == 1 ? "Revert \(revertable[0].filename) to Original?"
                : "Revert \(revertable.count.formatted()) Items to Original?"
            let text = await Self.revertText(for: revertable, leftOut: items.count - revertable.count, in: library)
            let choice = await host.ask(title, text, buttons: [
                .init(title: "Revert", isDestructive: true), .init(title: "Cancel", isCancel: true),
            ])
            guard choice == 0 else { return }
            do {
                guard case .reverted(let skipped) = try await SystemPhotos.revert(revertable, in: library) else { return }
                if skipped.count < revertable.count, library.url == self.library.url { load() }
                if !skipped.isEmpty {
                    let names = skipped.prefix(5).map(\.filename).joined(separator: ", ")
                    let hidden = skipped.contains(where: \.isHidden)
                        ? " Hidden items can only be changed while the Hidden album doesn’t need Touch ID or a password." : ""
                    await host.ask(skipped.count == 1 ? "1 Item Wasn’t Reverted" : "\(skipped.count.formatted()) Items Weren’t Reverted",
                                   "Photos didn’t revert \(names)\(skipped.count > 5 ? " and others" : "").\(hidden)",
                                   buttons: [.init(title: "OK")])
                }
            } catch {
                await host.ask("Can’t Revert", error.localizedDescription, buttons: [.init(title: "OK")])
            }
        }
    }

    /// What the user should know before the edits are gone.
    private static func revertText(for items: [Asset], leftOut: Int, in library: PhotosLibrary) async -> String {
        var parts = ["This removes all edits and the finished edited \(items.count == 1 ? "version" : "versions"), and can’t be undone. "
            + "To keep \(items.count == 1 ? "it" : "one"), cancel and choose Download and Save Edited File first."]
        if items.count == 1 {
            let edits = await Task.detached(priority: .userInitiated) { library.edits(for: items[0]) }.value
            if let edits, !edits.items.isEmpty {
                parts.append("Edits: " + edits.items.map { $0.isOn ? $0.name : "\($0.name) (off)" }.joined(separator: ", ") + ".")
            }
        }
        if items.contains(where: { $0.isEditedByCamera || $0.types.contains { [.portrait, .cinematic, .sloMo].contains($0) } }) {
            parts.append("Effects from the camera, such as Portrait, Cinematic or slo-mo, may be removed too.")
        }
        let shared = items.count { $0.source == .sharedLibrary }
        if shared > 0 { parts.append("In the Shared Library: \(shared.formatted()). Reverting changes them for everyone in it.") }
        if leftOut > 0 { parts.append("Left out: \(leftOut.formatted()), without edits, deleted or not in your library.") }
        return parts.joined(separator: "\n\n")
    }

    /// Goes on to the item after the deleted ones, or the one before if they were last.
    private func didDelete(_ ids: Set<Asset.ID>) {
        if let first = visible.firstIndex(where: { ids.contains($0.id) }), selection.isSubset(of: ids) {
            let next = visible[first...].first { !ids.contains($0.id) } ?? visible[..<first].last
            selection = next.map { [$0.id] } ?? []
        }
        if let viewer, !viewer.remove(ids) { self.viewer = nil }
        load()
    }

    func closeViewer() {
        viewer = nil
        // The viewer may have downloaded some.
        recheckOriginals()
    }

    /// Updates which originals are on this Mac, without reading the library again.
    func recheckOriginals() {
        filesRevision += 1
        let before = assets
        Task {
            let changed = await Task.detached(priority: .userInitiated) {
                Dictionary(before.compactMap { asset in asset.recheckingOriginal().map { (ObjectIdentifier(asset), $0) } },
                           uniquingKeysWith: { first, _ in first })
            }.value
            // The list may have been read again meanwhile. That one is up to date.
            guard !changed.isEmpty, assets.contains(where: { changed[ObjectIdentifier($0)] != nil }) else { return }
            assets = assets.map { changed[ObjectIdentifier($0)] ?? $0 }
            refresh()
            withExtendedLifetime(before) {}
        }
    }

    /// What the MCP server may read. During a reload, that is still the previous list.
    func snapshot() throws -> LibrarySnapshot {
        if case .failed(let error) = state {
            throw ToolError("The app can't read the Photos library: \(error.localizedDescription)")
        }
        guard !assets.isEmpty || !isLoading else {
            throw ToolError("The app is still reading the Photos library. Try again in a few seconds.")
        }
        return LibrarySnapshot(library: library, assets: assets, selection: selection)
    }

    private var isLoading: Bool {
        if case .loading = state { true } else { false }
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
                if !Task.isCancelled {
                    state = .loaded
                    reviewSentItems()
                }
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
        open(url)
    }

    private func open(_ url: URL) {
        UserDefaults.standard.set(url.path(percentEncoded: false), forKey: Self.pathKey)
        library = PhotosLibrary(url: url)
        viewer = nil
        selection = []
        assets = []
        totalCount = 0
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
