import AppKit
import PhotosLibraryKit

/// The menu for right-clicking the selected items in the list or grid.
@MainActor
enum ItemMenu {
    static func make(for model: LibraryModel) -> NSMenu? {
        let assets = model.selectedAssets
        guard let first = assets.first else { return nil }
        let library = model.library
        let isOne = assets.count == 1
        let count = assets.count.formatted()

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(Item("Open") { model.openViewer() })
        let inPhotos = Item("Open in Photos") { openInPhotos(first) }
        if !isOne {
            inPhotos.disable("Photos can only open one item at a time.")
        } else if !SystemPhotos.isSystemLibrary(library) {
            // Photos would look for the item in its own library.
            inPhotos.disable("This library isn’t the System Photo Library.")
        }
        menu.addItem(inPhotos)
        // For one item only: every file is in another folder, so Finder would open a window for each.
        if isOne {
            let full = library.fullURL(for: first)
            let file = full ?? library.previewURL(for: first)
            let show = Item(full == nil ? "Show Preview in Finder" : "Show in Finder") {
                if let file { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            }
            if file == nil { show.disable("There is no file for this item on this Mac.") }
            menu.addItem(show)
        }

        menu.addItem(.separator())
        let copy = Item(isOne ? "Copy" : "Copy \(count) Items") { copyFiles(assets, library) }
        let export = Item(isOne ? "Export…" : "Export \(count) Items…") { export(assets, library) }
        if !assets.allSatisfy({ library.fullURL(for: $0) != nil }) {
            let reason = isOne ? "The full version isn’t on this Mac." : "Some full versions aren’t on this Mac."
            copy.disable(reason)
            export.disable(reason)
        }
        menu.addItem(copy)
        menu.addItem(Item(isOne ? "Copy Filename" : "Copy Filenames") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(assets.map(\.filename).joined(separator: "\n"), forType: .string)
        })
        menu.addItem(export)

        // Reviewing is for choosing between items.
        if !isOne {
            menu.addItem(.separator())
            let review = Item("Review \(count) Items…") { model.startReview() }
            if !assets.contains(where: \.isReviewable) { review.disable("These items can’t be deleted from here.") }
            menu.addItem(review)
        }
        return menu
    }

    private static func openInPhotos(_ asset: Asset) {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Photos") else { return NSSound.beep() }
        NSWorkspace.shared.open([asset.photosAppURL], withApplicationAt: app, configuration: .init()) { @Sendable _, error in
            guard let error else { return }
            Task { @MainActor in show(error) }
        }
    }

    // MARK: - Files

    /// Copies files with their real names. Photos names the ones in its library by identifier.
    private static func copyFiles(_ assets: [Asset], _ library: PhotosLibrary) {
        let folder = FileManager.default.temporaryDirectory.appending(path: "Copied Items/\(UUID().uuidString)")
        Task {
            do {
                let files = try await copy(assets, library, to: folder)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.writeObjects(files as [NSURL])
            } catch {
                show(error)
            }
        }
    }

    private static func export(_ assets: [Asset], _ library: PhotosLibrary) {
        let panel = NSOpenPanel()
        panel.message = "Choose a folder to export to"
        panel.prompt = "Export"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task {
            do {
                NSWorkspace.shared.activateFileViewerSelecting(try await copy(assets, library, to: folder))
            } catch {
                show(error)
            }
        }
    }

    private static func copy(_ assets: [Asset], _ library: PhotosLibrary, to folder: URL) async throws -> [URL] {
        try await Task.detached(priority: .userInitiated) { try library.copyFiles(of: assets, to: folder) }.value
    }

    private static func show(_ error: any Error) {
        NSAlert(error: error).runModal()
    }

    private final class Item: NSMenuItem {
        private let handler: () -> Void

        init(_ title: String, handler: @escaping () -> Void) {
            self.handler = handler
            super.init(title: title, action: #selector(run), keyEquivalent: "")
            target = self
        }

        @available(*, unavailable)
        required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

        func disable(_ reason: String) {
            isEnabled = false
            toolTip = reason
        }

        @objc private func run() { handler() }
    }
}
