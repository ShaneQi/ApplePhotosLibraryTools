import AppKit
import PhotosLibraryKit
import SwiftUI

/// What can be done with the items in use. The right-click menus and the menu bar both show these.
@MainActor
struct ItemAction: Identifiable {
    enum Kind { case open, close, openInPhotos, showInFinder, copy, copyFilename, saveOriginal, saveEdited, review, delete }

    let kind: Kind
    let title: String
    /// Why it can't be done now.
    var problem: String?
    /// Whether right-click menus leave it out, rather than showing it as unavailable.
    var isIrrelevant = false
    let run: () -> Void

    nonisolated var id: Kind { kind }

    /// In groups, always all of them.
    static func groups(for model: LibraryModel) -> [[ItemAction]] {
        let assets = model.itemsInUse
        let library = model.library
        let first = assets.first
        let isOne = assets.count == 1
        let isMany = assets.count > 1
        let count = assets.count.formatted()
        let nothing = assets.isEmpty ? "Select an item first." : nil
        let isInList = model.viewer == nil && model.review == nil

        // Close takes the place of Open while an item fills the window.
        let open = if model.viewer != nil {
            ItemAction(kind: .close, title: "Close") { model.closeViewer() }
        } else if let review = model.review, review.showsSingle {
            ItemAction(kind: .close, title: "Close") { review.showsSingle = false }
        } else if let review = model.review {
            ItemAction(kind: .open, title: "Open") { review.showsSingle = true }
        } else {
            ItemAction(kind: .open, title: "Open", problem: nothing) { model.openViewer() }
        }

        var inPhotos = ItemAction(kind: .openInPhotos, title: "Open in Photos", problem: nothing) {
            if let first { openInPhotos(first) }
        }
        if isMany {
            inPhotos.problem = "Photos can only open one item at a time."
        } else if isOne, !SystemPhotos.isSystemLibrary(library) {
            // Photos would look for the item in its own library.
            inPhotos.problem = "This library isn’t the System Photo Library."
        }

        let full = isOne ? first.flatMap(library.fullURL) : nil
        let file = full ?? (isOne ? first.flatMap(library.previewURL) : nil)
        var show = ItemAction(kind: .showInFinder, title: isOne && full == nil ? "Show Preview in Finder" : "Show in Finder",
                              problem: nothing) {
            if let file { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        }
        if isMany {
            // Every file is in another folder, so Finder would open a window for each.
            (show.problem, show.isIrrelevant) = ("Finder can only show one item at a time.", true)
        } else if isOne, file == nil {
            show.problem = "There is no file for this item on this Mac."
        }

        var filesProblem = nothing
        if isOne, full == nil {
            filesProblem = MissingFiles.one.errorDescription
        } else if isMany, assets.count <= 500, !assets.allSatisfy({ library.fullURL(for: $0) != nil }) {
            // Looking for more files than that takes too long here. Copying checks again anyway.
            filesProblem = MissingFiles.some.errorDescription
        }
        let copy = ItemAction(kind: .copy, title: isMany ? "Copy \(count) Items" : "Copy", problem: filesProblem) {
            copyFiles(assets, library)
        }
        let copyName = ItemAction(kind: .copyFilename, title: isMany ? "Copy Filenames" : "Copy Filename", problem: nothing) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(assets.map(\.filename).joined(separator: "\n"), forType: .string)
        }
        func isSaving(_ asset: Asset, _ version: SystemPhotos.FileVersion) -> Bool {
            model.saves.contains { $0.isRunning && $0.version == version && $0.assets.contains { $0.id == asset.id } }
        }
        var saveOriginal = ItemAction(kind: .saveOriginal, title: isMany ? "Download and Save \(count) Originals…" : "Download and Save Original…",
                                      problem: nothing) {
            model.saveFiles(.original, of: assets)
        }
        if isOne, let first {
            if isSaving(first, .original) {
                saveOriginal.problem = "The original is being saved already."
            } else if library.originalURLs(for: first) == nil {
                // What is on this Mac can be copied without Photos.
                if first.isTrashed {
                    saveOriginal.problem = "This item is deleted, and its original isn’t on this Mac."
                } else if !SystemPhotos.isSystemLibrary(library) {
                    saveOriginal.problem = "The original isn’t on this Mac, and this library isn’t the System Photo Library."
                }
            }
        }

        var saveEdited = ItemAction(kind: .saveEdited, title: "Download and Save Edited File…", problem: nothing) {
            if let first { model.saveFiles(.edited, of: [first]) }
        }
        if isMany {
            (saveEdited.problem, saveEdited.isIrrelevant) = ("Edited files can only be saved one item at a time.", true)
        } else if let first, !first.isEdited {
            (saveEdited.problem, saveEdited.isIrrelevant) = ("This item has no edits.", true)
        } else if first?.isTrashed == true {
            saveEdited.problem = "This item is deleted."
        } else if isOne, !SystemPhotos.isSystemLibrary(library) {
            saveEdited.problem = "This library isn’t the System Photo Library."
        } else if let first, isSaving(first, .edited) {
            saveEdited.problem = "The edited file is being saved already."
        }

        var review = ItemAction(kind: .review, title: isMany ? "Review \(count) Items…" : "Review…", problem: nothing) {
            model.startReview()
        }
        // Reviewing is for choosing between items.
        review.isIrrelevant = !isMany
        if !isInList {
            review.problem = "Go back to the list to review items."
        } else if !assets.isEmpty, !assets.contains(where: \.isReviewable) {
            review.problem = "These items can’t be deleted from here."
        }

        var delete = ItemAction(kind: .delete, title: isMany ? "Delete \(count) Items" : "Delete", problem: nothing) {
            // Asks again rather than use the ones from when the menu was made.
            model.delete(model.itemsInUse)
        }
        if model.review != nil {
            (delete.problem, delete.isIrrelevant) = ("Done deletes everything you don’t keep.", true)
        } else if model.isDeleting {
            delete.problem = "Items are being deleted already."
        } else if !assets.isEmpty, !SystemPhotos.isSystemLibrary(library) {
            delete.problem = "This library isn’t the System Photo Library."
        } else if !assets.isEmpty, !assets.contains(where: \.isReviewable) {
            delete.problem = isMany ? "These items can’t be deleted from here." : "This item can’t be deleted from here."
        }
        return [[open, inPhotos, show], [copy, copyName], [saveOriginal, saveEdited], [review], [delete]]
    }

    /// Without a menu. Beeps if it can't be done now.
    static func perform(_ kind: Kind, for model: LibraryModel) {
        let action = groups(for: model).joined().first { $0.kind == kind }
        if let action, action.problem == nil { action.run() } else { NSSound.beep() }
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

    private static func copy(_ assets: [Asset], _ library: PhotosLibrary, to folder: URL) async throws -> [URL] {
        try await Task.detached(priority: .userInitiated) {
            guard assets.allSatisfy({ library.fullURL(for: $0) != nil }) else {
                throw assets.count == 1 ? MissingFiles.one : .some
            }
            return try library.copyFiles(of: assets, to: folder)
        }.value
    }

    private static func show(_ error: any Error) {
        NSAlert(error: error).runModal()
    }

    private enum MissingFiles: LocalizedError {
        case one, some

        var errorDescription: String? {
            switch self {
            case .one: "The full version isn’t on this Mac."
            case .some: "Some full versions aren’t on this Mac."
            }
        }
    }
}

/// The right-click menu for the items in use.
@MainActor
enum ItemMenu {
    static func make(for model: LibraryModel) -> NSMenu? {
        guard !model.itemsInUse.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for group in ItemAction.groups(for: model).map({ $0.filter { !$0.isIrrelevant } }) where !group.isEmpty {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            for action in group { menu.addItem(Item(action.title, problem: action.problem, handler: action.run)) }
        }
        return menu
    }

    private final class Item: NSMenuItem {
        private let handler: () -> Void

        init(_ title: String, problem: String?, handler: @escaping () -> Void) {
            self.handler = handler
            super.init(title: title, action: #selector(run), keyEquivalent: "")
            target = self
            isEnabled = problem == nil
            toolTip = problem
        }

        @available(*, unavailable)
        required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

        @objc private func run() { handler() }
    }
}

/// The menu bar only learns of a new selection when a menu opens, so until then its shortcuts would do
/// nothing, or act as for the previous one. The window handles them first.
@MainActor
enum ItemShortcuts {
    /// Returns whether the key was used.
    static func handle(_ event: NSEvent, for model: LibraryModel) -> Bool {
        let kind: ItemAction.Kind
        switch (event.modifierFlags.intersection([.command, .shift, .option, .control]), event.keyCode) {
        case (.command, 51): // Backspace
            // While the user types, for example a search, it is for the text.
            if let text = event.window?.firstResponder as? NSTextView, text.isEditable {
                text.deleteToBeginningOfLine(nil)
                return true
            }
            kind = .delete
        case ([.command, .shift], _) where event.charactersIgnoringModifiers?.lowercased() == "r": kind = .review
        default: return false
        }
        guard !event.isARepeat else { return true }
        ItemAction.perform(kind, for: model)
        return true
    }
}

/// The same actions in the menu bar, where all of them always show.
struct ItemCommands: View {
    let model: LibraryModel

    var body: some View {
        let groups = ItemAction.groups(for: model)
        ForEach(groups.indices, id: \.self) { index in
            if index > 0 { Divider() }
            ForEach(groups[index]) { action in
                let button = Button(action.title) { action.run() }
                    .disabled(action.problem != nil)
                    .help(action.problem ?? "")
                if action.kind == .review {
                    button.keyboardShortcut("r", modifiers: [.command, .shift])
                } else if action.kind == .delete {
                    button.keyboardShortcut(.delete, modifiers: .command)
                } else {
                    button
                }
            }
        }
    }
}
