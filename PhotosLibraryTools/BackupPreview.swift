import AppKit
import LibraryBackup
import PhotosLibraryKit
import SwiftUI

/// Works out what a backup of iCloud Photos would do. It only reads: nothing is copied to the backup, and
/// nothing in Photos changes.
@MainActor @Observable
final class BackupPreview {
    enum State {
        case idle
        case running(String)
        case failed(any Error)
        case ready(Result)
    }

    struct Result: Sendable {
        let library: CloudLibrary
        let libraryURL: URL
        let plan: BackupPlan
        let folder: BackupFolder.State
        let folderURL: URL
        /// Nil if it couldn't be found out.
        let local: Set<Fingerprint>?
        var warnings: [BackupPlan.Warning]
    }

    private(set) var state = State.idle
    private(set) var folder: URL
    private var task: Task<Void, Never>?

    private static let folderKey = "backupFolderPath"
    /// The number of visible items per library in the last preview that had no warning about it.
    private static let countsKey = "backupPreviewItemCounts"

    init() {
        folder = UserDefaults.standard.string(forKey: Self.folderKey).map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? BackupFolder.defaultURL
    }

    var isRunning: Bool { if case .running = state { true } else { false } }

    func start(_ library: URL) {
        guard !isRunning else { return }
        let folder = folder
        let before = Self.counts[library.path(percentEncoded: false)]
        state = .running("Reading iCloud’s list of photos…")
        task = Task {
            do {
                let result = try await Self.run(library, folder, before) { stage in
                    await MainActor.run { if self.isRunning { self.state = .running(stage) } }
                }
                try Task.checkCancellation()
                state = .ready(result)
                if !result.warnings.contains(where: \.isFewerItems) { remember(result) }
            } catch {
                state = Task.isCancelled ? .idle : .failed(error)
            }
        }
    }

    func cancel() { task?.cancel() }

    /// Forgets a result that belongs to another library or folder.
    func reset() {
        task?.cancel()
        if !isRunning { state = .idle }
    }

    @concurrent private nonisolated static func run(
        _ library: URL, _ folderURL: URL, _ before: Int?, _ report: @Sendable (String) async -> Void
    ) async throws -> Result {
        let cloud = try CloudLibrary(library: library)
        await report("Checking which files are on this Mac…")
        let local = try? LocalFiles.fingerprints(library: library)
        try Task.checkCancellation()
        await report("Listing the files in the backup folder…")
        let folder = try BackupFolder.read(folderURL)
        var contents: BackupFolder?
        switch folder {
        case .ready(let found): contents = found
        case .notCreated: contents = BackupFolder()
        case .notReachable, .unreadable: break
        }
        let known = contents == nil ? nil : try BackupRecords.newestComplete(in: folderURL)?.known
        let plan = BackupPlan(library: cloud, folder: contents, known: known ?? [:])
        return Result(library: cloud, libraryURL: library, plan: plan, folder: folder, folderURL: folderURL, local: local,
                      warnings: plan.warnings(library: cloud, before: before))
    }

    // MARK: - The number of items last time

    private static var counts: [String: Int] {
        UserDefaults.standard.dictionary(forKey: countsKey) as? [String: Int] ?? [:]
    }

    private func remember(_ result: Result) {
        var counts = Self.counts
        counts[result.libraryURL.path(percentEncoded: false)] = result.plan.visibleItemCount
        UserDefaults.standard.set(counts, forKey: Self.countsKey)
    }

    /// Until this, each preview warns again.
    func acceptFewerItems() {
        guard case .ready(var result) = state else { return }
        remember(result)
        result.warnings.removeAll(where: \.isFewerItems)
        state = .ready(result)
    }

    // MARK: - Folders

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.message = "Choose the folder to compare your library with. Nothing in it is changed."
        panel.prompt = "Choose"
        panel.directoryURL = folder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.standard.set(url.path(percentEncoded: false), forKey: Self.folderKey)
        folder = url
        reset()
    }

    func useDefaultFolder() {
        UserDefaults.standard.removeObject(forKey: Self.folderKey)
        folder = BackupFolder.defaultURL
        reset()
    }

    func saveLists(_ result: Result) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = "Choose where to put a new folder with the lists. They contain file names and dates."
        panel.prompt = "Save Lists"
        panel.directoryURL = .downloadsDirectory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let saved = try BackupLists.save(result.plan, local: result.local, in: url, library: result.libraryURL, backup: result.folderURL)
            NSWorkspace.shared.activateFileViewerSelecting([saved])
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn’t Save the Lists"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}

private extension BackupPlan.Warning {
    var isFewerItems: Bool { if case .fewerItems = self { true } else { false } }

    var text: String {
        switch self {
        case .largeArchive(let count):
            "\(count.formatted()) files would move to the archive, more than \(BackupPlan.largeArchiveCount). Check the list before a backup."
        case .wrongSize(let count):
            "\(count.formatted()) files in the backup have the wrong size, so they may be damaged or still being copied. They don’t count as saved, and a backup won’t replace them."
        case .fewerItems(let now, let before):
            "Your library has far fewer items than in the last preview: \(now.formatted()) instead of \(before.formatted()). Check that Photos has finished syncing."
        case .unreadableFiles(let count):
            "\(count.formatted()) files are listed without a usable fingerprint, so they can’t be compared."
        case .missingOriginals(let count):
            "\(count.formatted()) items have no original in iCloud’s list, so it wouldn’t be backed up."
        }
    }
}

// MARK: - The window

struct BackupPreviewView: View {
    static let windowID = "backup-preview"

    let library: URL
    @State private var preview = BackupPreview()

    var body: some View {
        Form {
            Section {
                LabeledContent("Library", value: library.deletingPathExtension().lastPathComponent)
                LabeledContent("Backup folder") {
                    VStack(alignment: .trailing, spacing: 6) {
                        Text(preview.folder.path(percentEncoded: false)).textSelection(.enabled)
                        HStack {
                            if preview.folder != BackupFolder.defaultURL {
                                Button("Use Default") { preview.useDefaultFolder() }
                            }
                            Button("Choose…") { preview.chooseFolder() }
                        }
                        .disabled(preview.isRunning)
                    }
                }
            } footer: {
                Text("This is only a preview. It doesn’t copy or download photos, and it changes nothing in Photos or the backup folder.")
                    .footer()
            }
            content
        }
        .formStyle(.grouped)
        .frame(minWidth: 520, minHeight: 360)
        .toolbar {
            if case .ready(let result) = preview.state {
                ToolbarItem {
                    Button("Save Lists…", systemImage: "square.and.arrow.down") { preview.saveLists(result) }
                        .labelStyle(.titleAndIcon)
                        .help("Save the lists of files as CSV, for a spreadsheet")
                }
            }
            ToolbarItem {
                if preview.isRunning {
                    Button("Cancel") { preview.cancel() }
                } else {
                    Button("Make Preview", systemImage: "arrow.clockwise") { preview.start(library) }
                        .labelStyle(.titleAndIcon)
                        .help("Compare the library with the backup folder")
                }
            }
        }
        .onChange(of: library) { preview.reset() }
    }

    @ViewBuilder private var content: some View {
        switch preview.state {
        case .idle:
            Section {
                Button("Make Preview") { preview.start(library) }
            }
        case .running(let stage):
            Section {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(stage)
                }
            }
        case .failed(let error):
            Section {
                Label(error.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                if error as? BackupError == .accessDenied {
                    Text("In System Settings, allow Photos Library Tools under Privacy & Security > Full Disk Access, then try again.")
                    Button("Open System Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                    }
                }
            }
        case .ready(let result):
            BackupResultView(result: result) { preview.acceptFewerItems() }
        }
    }
}

private struct BackupResultView: View {
    let result: BackupPreview.Result
    let onAccept: () -> Void

    var body: some View {
        notes
        if let difference = result.plan.difference {
            files("Would Be Saved", difference.toSave)
            Section {
                row("Already saved", FileTotal(difference.saved))
                row("Would come back from the archive", FileTotal(difference.fromArchive))
            }
            archive(difference.toArchive)
            if !difference.notRecorded.isEmpty {
                Section {
                    LabeledContent("Not recorded by an earlier backup", value: Self.count(difference.notRecorded.count))
                } footer: {
                    Text("Nothing uses these files, but a backup didn’t put them there either. They are left alone.").footer()
                }
            }
        } else {
            files("Files to Keep", result.plan.files)
        }
        Section("Skipped") {
            LabeledContent("Hidden items", value: result.plan.hiddenItemCount.formatted())
            LabeledContent("Items in Recently Deleted", value: result.plan.deletedItemCount.formatted())
        }
        Section {
            LabeledContent("Items to back up", value: result.plan.visibleItemCount.formatted())
            row("Their files", FileTotal(result.plan.files))
            if result.plan.editedWithoutFileCount > 0 {
                LabeledContent("Edited items without a finished file", value: result.plan.editedWithoutFileCount.formatted())
            }
            if let date = result.library.modified {
                LabeledContent("iCloud’s list last changed", value: date.formatted(date: .abbreviated, time: .shortened))
            }
        } header: {
            Text("Library")
        } footer: {
            if result.plan.editedWithoutFileCount > 0 {
                Text("Photos makes no finished file for some edits, such as slow motion. The originals are kept.").footer()
            }
        }
    }

    @ViewBuilder private var notes: some View {
        let warnings = result.warnings
        if folderNote != nil || !warnings.isEmpty {
            Section {
                if let folderNote { Label(folderNote.text, systemImage: folderNote.symbol) }
                ForEach(warnings.indices, id: \.self) { index in
                    HStack {
                        Label(warnings[index].text, systemImage: "exclamationmark.triangle.fill")
                        if case .fewerItems = warnings[index] {
                            Spacer()
                            Button("This Is Right", action: onAccept)
                        }
                    }
                }
            }
        }
    }

    private var folderNote: (text: String, symbol: String)? {
        switch result.folder {
        case .notReachable(let volume):
            ("“\(volume)” isn’t connected, so there is nothing to compare with. Connect it in Finder and make the preview again. Below is everything a full backup holds.", "externaldrive.badge.xmark")
        case .notCreated:
            ("The backup folder hasn’t been created yet, so nothing is saved.", "folder.badge.questionmark")
        case .unreadable(let why):
            ("The backup folder couldn’t be read, so there is nothing to compare with. \(why) Below is everything a full backup holds.", "exclamationmark.triangle.fill")
        case .ready(let folder):
            if !folder.unexpected.isEmpty {
                ("\(folder.unexpected.count.formatted()) files in the backup folder don’t have the expected name or place. They don’t count as saved.", "questionmark.folder")
            } else if folder.files.isEmpty && folder.archived.isEmpty {
                ("The backup folder exists, but there are no saved files in it.", "folder")
            } else {
                nil
            }
        }
    }

    private func files(_ title: String, _ files: [BackupPlan.File]) -> some View {
        Section(title) {
            ForEach(FileKind.allCases, id: \.self) { kind in
                let some = files.filter { $0.file.kind == kind }
                if !some.isEmpty { row(kind.title, FileTotal(some)) }
            }
            row("Total", FileTotal(files)).fontWeight(.semibold)
            if let local = result.local {
                if !files.isEmpty {
                    row("On this Mac already", FileTotal(files.filter { local.contains($0.id) }))
                    row("To download from iCloud", FileTotal(files.filter { !local.contains($0.id) }))
                }
            } else {
                Text("Couldn’t find out which of these are on this Mac.").foregroundStyle(.secondary)
            }
        }
    }

    private func archive(_ files: [BackupPlan.ArchivedFile]) -> some View {
        Section {
            ForEach(BackupPlan.ArchiveReason.allCases, id: \.self) { reason in
                let count = files.count { $0.reason == reason }
                if count > 0 { LabeledContent(reason.title, value: Self.count(count)) }
            }
            LabeledContent("Total", value: Self.count(files.count)).fontWeight(.semibold)
        } header: {
            Text("Would Move to the Archive")
        } footer: {
            if files.contains(where: { $0.reason == .unknown }) {
                Text("iCloud no longer lists the unknown files. They may be replaced or reverted edits, or items deleted for good.").footer()
            }
        }
    }

    private func row(_ title: String, _ total: FileTotal) -> some View {
        LabeledContent(title) {
            VStack(alignment: .trailing) {
                Text(Self.count(total.count) + (total.bytes > 0 ? ", " + Int64(total.bytes).formatted(.byteCount(style: .file)) : "")).monospacedDigit()
                if total.unknownSizeCount > 0 {
                    Text("plus \(Self.count(total.unknownSizeCount)) of unknown size").font(.caption)
                }
            }
        }
    }

    private static func count(_ count: Int) -> String { count == 1 ? "1 file" : "\(count.formatted()) files" }
}

private extension Text {
    /// A form would align the lines of a long footer to the right.
    func footer() -> some View { multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading) }
}

private extension FileKind {
    var title: String {
        switch self {
        case .original: "Original photos and videos"
        case .livePhotoVideo: "Live Photo videos"
        case .editedPhoto: "Finished edited photos"
        case .editedVideo: "Finished edited videos"
        case .editedLivePhotoVideo: "Edited Live Photo videos"
        }
    }
}

private extension BackupPlan.ArchiveReason {
    var title: String {
        switch self {
        case .deleted: "Deleted"
        case .hidden: "Hidden"
        case .editReplaced: "Edit replaced by a newer one"
        case .editReverted: "Edit reverted"
        case .unknown: "Unknown"
        }
    }
}
