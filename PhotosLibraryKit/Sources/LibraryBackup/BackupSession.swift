import Foundation

/// The work and the state of one run. Used from one task at a time.
final class BackupSession {
    private let run: BackupRun
    private let log: BackupLog
    private let options: BackupOptions
    private let name: RunName
    private var store: BackupStore!
    private var isLocked = false
    private var progress = BackupProgress()
    private var stepStart: Date?

    /// Why this run isn't complete, if it isn't.
    private(set) var problem: String?
    /// Whether moving and removing is off, because the user said so or this is a trial.
    private var savesOnly = false

    private var copy: DatabaseCopy!
    private var library: CloudLibrary!
    private var plan: BackupPlan!
    private var folder = BackupFolder()
    private var local: Set<Fingerprint> = []
    private var localIDs: [String: [String]] = [:]
    /// Where each saved file is.
    private var paths: [Fingerprint: String] = [:]
    private var failures: [(file: BackupPlan.File, reason: String, isGone: Bool)] = []
    private var previous: BackupRecords.Complete?

    private var saved = (count: 0, bytes: 0)
    private var broughtBack = 0
    private var archived = 0
    private var removed = 0

    init(_ run: BackupRun) {
        (self.run, log, options, name) = (run, run.log, run.options, run.name)
    }

    func work() async throws {
        defer { unlock() }
        try await check()
        try await copyDatabase()
        try await compare()
        try await bringBack()
        try await save()
        try await writeLists()
        try await archive()
        try await cleanUp()
        try await finish()
    }

    // MARK: - Steps

    private func begin(_ step: BackupStep) async throws {
        endStep()
        try await checkpoint()
        log.begin(step)
        log.info("Step \(step.rawValue) of \(BackupStep.allCases.count), \(step.name), started.")
        stepStart = options.now()
        progress = BackupProgress()
        progress.step = step
        progress.failureCount = failures.count
        run.report(progress)
    }

    private func endStep() {
        guard let start = stepStart else { return }
        stepStart = nil
        log.info("Step ended after \(durationText(options.now().timeIntervalSince(start))).")
        mirrorLog()
    }

    /// Waits while paused. Throws if the run was stopped, the log fails or the NAS went away.
    private func checkpoint() async throws {
        try Task.checkCancellation()
        if run.pause.isPaused {
            log.info("Paused.")
            while run.pause.isPaused { try await Task.sleep(for: .milliseconds(200)) }
            log.info("Continued.")
        }
        try log.check()
        if let store, !store.isConnected { throw BackupStop("The backup folder isn’t there any more. Was the NAS disconnected?") }
    }

    private func ask(_ question: BackupQuestion, _ text: String) async throws -> BackupAnswer {
        log.warning("Question: \(text)")
        mirrorLog()
        let answer = await run.ask(question)
        log.info("Answer: \(answer.rawValue).")
        try Task.checkCancellation()
        if answer == .stop { throw CancellationError() }
        return answer
    }

    /// The log in the backup folder is a copy of the one on this Mac.
    private func mirrorLog() {
        guard let store, isLocked, store.isConnected else { return }
        do {
            try store.createFolder("logs")
            try store.replace("logs/\(name).log", with: Data(contentsOf: log.url))
        } catch {
            log.warning("The log couldn’t be copied to the backup folder. \(describe(error))")
        }
    }

    // MARK: 1

    private func check() async throws {
        try await begin(.check)
        switch try BackupFolder.read(options.folder) {
        case .notReachable(let volume): throw BackupStop("“\(volume)” isn’t connected.")
        case .unreadable(let why): throw BackupStop("The backup folder couldn’t be read. \(why)")
        case .notCreated: log.info("The backup folder doesn’t exist yet. Creating it.")
        case .ready: log.info("The backup folder is there.")
        }
        store = try BackupStore(options.folder)
        try lock()
        try store.createFolder("logs")
        try store.replace("logs/\(name).log", with: Data(contentsOf: log.url))
        log.info("The backup folder can be written to. The log is copied to logs/\(name).log after each step.")

        let runs = try ["archive", "database"].flatMap { try store.names(in: $0) }.compactMap { RunName($0) }
        if let newest = runs.max() {
            log.info("Newest folder of an earlier run: \(newest).")
            // A day of room for other time zones.
            if newest.date.timeIntervalSince(options.now()) > 86_400 {
                throw BackupStop("The newest backup, \(newest), is in the future. Check the date of this Mac, because clean-up depends on it.")
            }
        }
        logFreeSpace()
        for line in try await run.source.prepare() { log.info(line) }
    }

    private func logFreeSpace() {
        for (name, url) in [("this Mac", options.temporary), ("the backup disk", store.root)] {
            log.info("Free space on \(name): \(options.freeBytes(url).map(sizeText) ?? "unknown").")
        }
    }

    /// Two runs at once would get in each other's way.
    private func lock() throws {
        let host = ProcessInfo.processInfo.hostName
        if try store.exists(BackupStore.lockName) {
            let text = String(decoding: try store.read(BackupStore.lockName), as: UTF8.self)
            let parts = text.split(separator: "\n").map(String.init)
            guard parts.count >= 2, parts[0] == host, let process = Int32(parts[1]), kill(process, 0) != 0, errno == ESRCH else {
                throw BackupStop("Another backup seems to be running (\(parts.joined(separator: ", "))). If not, delete the file \(BackupStore.lockName) in the backup folder and try again.")
            }
            log.warning("An earlier backup on this Mac ended without finishing (\(parts.joined(separator: ", "))). Continuing from what it saved.")
            try store.remove(BackupStore.lockName)
        }
        try store.write(Data("\(host)\n\(ProcessInfo.processInfo.processIdentifier)\n\(name)\n".utf8), to: BackupStore.lockName)
        isLocked = true
    }

    private func unlock() {
        guard isLocked else { return }
        do {
            if store.isConnected { try store.remove(BackupStore.lockName) }
        } catch {
            log.warning("\(BackupStore.lockName) couldn’t be removed from the backup folder. \(describe(error))")
        }
    }

    // MARK: 2

    private func copyDatabase() async throws {
        try await begin(.copyDatabase)
        while await run.isPhotosOpen() {
            if try await ask(.closePhotos, "Photos is open. Close it, so that its database can be copied?") == .goOn {
                try await Task.sleep(for: .milliseconds(500))
            }
        }
        log.info("Photos is closed.")
        copy = try CloudLibrary.copyDatabase(of: options.library, in: options.temporary)
        for file in databaseFiles { log.info("Copied \(file.lastPathComponent), \(sizeText(size(file))).") }
        library = try CloudLibrary(copy)
        log.info("The copy is complete and readable. iCloud’s list last changed \(copy.modified?.formatted(.iso8601) ?? "at an unknown time").")
        local = try LocalFiles.fingerprints(library: options.library, temporary: options.temporary)
        localIDs = try LocalItems.ids(library: options.library, temporary: options.temporary)
        log.info("\(local.count) files are on this Mac. Photos knows \(localIDs.count) iCloud items here. Photos can be opened again.")
    }

    private var databaseFiles: [URL] {
        [copy.url, URL(filePath: copy.url.path(percentEncoded: false) + "-wal")]
            .filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    private func size(_ url: URL) -> Int {
        (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)))?[.size] as? Int ?? 0
    }

    // MARK: 3

    private func compare() async throws {
        try await begin(.compare)
        guard case .ready(let folder) = try BackupFolder.read(store.root) else {
            throw BackupStop("The backup folder couldn’t be listed.")
        }
        self.folder = folder
        paths = folder.files
        log.info("The backup has \(folder.files.count) files, and \(folder.archived.count) in the archive.")
        for path in folder.unexpected { log.warning("Ignoring \(path), which has an unexpected name or place.") }
        previous = try BackupRecords.newestComplete(in: store.root)
        log.info(previous.map { "Last complete backup: \($0.run), \($0.known.count) files." } ?? "No backup is complete yet.")

        plan = BackupPlan(library: library, folder: folder, known: previous?.known ?? [:])
        let difference = plan.difference!
        logLibrary()
        for file in difference.saved { log.detail("Saved already: \(about(file)), \(paths[file.id] ?? "").") }
        for file in difference.fromArchive { log.detail("Needed again: \(about(file)), \(folder.archived[file.id] ?? "").") }
        for file in difference.toSave { log.detail("Missing: \(about(file)), \(local.contains(file.id) ? "on this Mac" : "only in iCloud").") }
        for file in difference.toArchive { log.detail("No longer used: \(about(file)), reason: \(file.reason.listName).") }
        for file in difference.notRecorded {
            log.detail("Not recorded by an earlier run, and not used: \(about(file)), reason: \(file.reason.listName). Leaving it alone.")
        }
        if !difference.notRecorded.isEmpty {
            log.warning("\(difference.notRecorded.count) files that nothing uses weren’t recorded by an earlier run. They are left where they are.")
        }
        for file in difference.wrongSize {
            let reason = "The file in the backup has \(folder.sizes[file.id] ?? 0) bytes instead of \(file.size ?? 0)"
            log.warning("Not counted as saved: \(about(file)), \(paths[file.id] ?? ""). \(reason). It isn’t replaced. Check it, and remove it to have it saved again.")
            paths[file.id] = nil
            failures.append((file, reason, false))
        }
        for (title, files) in [("Files to keep", plan.files), ("Saved already", difference.saved),
                               ("To bring back from the archive", difference.fromArchive), ("To save", difference.toSave)] {
            let total = FileTotal(files)
            log.info("\(title): \(total.count) files, \(sizeText(total.bytes))" + (total.unknownSizeCount > 0 ? ", \(total.unknownSizeCount) of unknown size." : "."))
        }
        let reasons = BackupPlan.ArchiveReason.allCases.compactMap { reason in
            let count = difference.toArchive.count { $0.reason == reason }
            return count > 0 ? "\(count) \(reason.listName)" : nil
        }
        log.info("To archive: \(difference.toArchive.count) files" + (reasons.isEmpty ? "." : ": " + reasons.joined(separator: ", ") + "."))

        let needed = FileTotal(difference.toSave.prefix(options.limit ?? .max)).bytes
        if let free = options.freeBytes(store.root), free < needed + 1_000_000_000 {
            throw BackupStop("The backup disk has \(sizeText(free)) free, and \(sizeText(needed)) is needed.")
        }
        if options.limit != nil { savesOnly(because: "This was a trial.") }
        if !difference.wrongSize.isEmpty {
            savesOnly(because: "\(difference.wrongSize.count) files in the backup have the wrong size.")
        }
        try await askAboutTheLibrary()
    }

    private func logLibrary() {
        log.info("Items: \(plan.visibleItemCount) to back up. Skipped: \(plan.hiddenItemCount) hidden and \(plan.deletedItemCount) in Recently Deleted.")
        let kept = Set(plan.files.map(\.id))
        for item in library.items where !item.isVisible {
            for file in item.files {
                log.detail("Skipped: \(file.kind.listName) of \(item.fileName ?? item.id), \(file.fingerprint.rawValue), \(item.isDeleted ? "in Recently Deleted" : "hidden")"
                    + (kept.contains(file.fingerprint) ? ". A visible item uses it too, so it is kept." : "."))
            }
        }
        if plan.editedWithoutFileCount > 0 { log.info("\(plan.editedWithoutFileCount) edited items have no finished file, such as slow motion. Their originals are kept.") }
    }

    private func askAboutTheLibrary() async throws {
        guard !savesOnly else { return }
        for warning in plan.warnings(library: library, before: previous?.visibleItemCount) {
            let answer: BackupAnswer
            switch warning {
            case .wrongSize: continue
            case .largeArchive(let count):
                answer = try await ask(.largeArchive(count), "\(count) files would move to the archive, more than \(BackupRun.largeArchiveCount). Go on?")
            case .fewerItems(let now, let before):
                answer = try await ask(.fewerItems(now: now, before: before), "The library has \(now) items, and the last complete backup had \(before). Go on?")
            case .unreadableFiles(let count), .missingOriginals(let count):
                answer = try await ask(.incompleteList(count), "iCloud’s list doesn’t fully describe \(count) files or originals. Go on?")
            }
            if answer == .saveOnly { return savesOnly(because: "You chose to only save new files.") }
        }
    }

    private func savesOnly(because reason: String) {
        savesOnly = true
        problem = reason
    }

    private func about(_ file: BackupPlan.File) -> String {
        "\(file.file.kind.listName) of \(file.items.first?.fileName ?? file.items.first?.id ?? "?")"
            + (file.items.count > 1 ? " and \(file.items.count - 1) more" : "")
            + ", \(file.size.map(sizeText) ?? "unknown size"), \(file.id.rawValue)"
    }

    private func about(_ file: BackupPlan.ArchivedFile) -> String {
        let name = file.items.first?.fileName ?? file.known?.fileName ?? ""
        return "\(file.kind?.listName ?? "file") of \(name.isEmpty ? "an unknown item" : name), \(file.fingerprint.rawValue), \(file.path)"
    }

    // MARK: 4

    private func bringBack() async throws {
        try await begin(.bringBack)
        let files = plan.difference!.fromArchive
        if files.isEmpty { return log.info("No archived file is needed again.") }
        progress.totalFileCount = files.count
        for file in files {
            try await checkpoint()
            guard let path = folder.archived[file.id] else { continue }
            let target = "files/\(file.id.folder)/\((path as NSString).lastPathComponent)"
            log.info("Moving back \(path) to \(target), because a visible item uses it again: \(about(file)).")
            try store.createFolder("files/\(file.id.folder)")
            try store.move(path, to: target)
            log.info("Moved back \(target).")
            paths[file.id] = target
            broughtBack += 1
            progress.fileCount += 1
            run.report(progress)
        }
    }

    // MARK: 5

    private func save() async throws {
        try await begin(.save)
        for path in folder.unfinished {
            log.info("Removing \(path), which an interrupted backup was still copying.")
            try store.remove(path)
            log.info("Removed \(path).")
        }
        let missing = plan.difference!.toSave
        let files = Array(missing.prefix(options.limit ?? .max))
        if files.isEmpty { return log.info("No file is missing.") }
        progress.totalFileCount = files.count
        progress.totalBytes = FileTotal(files).bytes
        run.report(progress)
        let staging = try StagingFolder(in: options.temporary)
        log.info("Files are kept in \(staging.url.path(percentEncoded: false)) on this Mac until they are saved.")

        let start = options.now()
        var failuresInARow = 0
        try await withThrowingTaskGroup(of: SaveResult.self) { group in
            var next = 0
            func add() async throws {
                guard next < files.count else { return }
                try await checkpoint()
                let file = files[next]
                next += 1
                let worker = SaveWorker(
                    file: file, label: "File \(next) of \(files.count)", about: about(file),
                    request: FileRequest(file: file.file, localIDs: file.items.flatMap { localIDs[$0.id] ?? [] }),
                    isLocal: local.contains(file.id), log: log, store: store, source: run.source, options: options, staging: staging.url)
                group.addTask { try await worker.save() }
            }
            for _ in 0..<max(1, options.workerCount) { try await add() }
            while let result = try await group.next() {
                switch result {
                case .saved(let file, let path, let bytes):
                    paths[file.id] = path
                    saved = (saved.count + 1, saved.bytes + bytes)
                    failuresInARow = 0
                case .failed(let file, let reason):
                    failures.append((file, reason, false))
                    failuresInARow += 1
                    if failuresInARow >= BackupRun.failureLimit {
                        throw BackupStop("\(failuresInARow) files in a row couldn’t be saved. The last problem: \(reason)")
                    }
                }
                progress.fileCount += 1
                progress.bytes = saved.bytes
                progress.failureCount = failures.count
                run.report(progress)
                if progress.fileCount % 100 == 0 {
                    log.info("\(progress.fileCount) of \(files.count) files done, \(sizeText(saved.bytes)) of \(sizeText(progress.totalBytes)), \(failures.count) failed, \(durationText(options.now().timeIntervalSince(start))) so far.")
                    logFreeSpace()
                    mirrorLog()
                }
                try await add()
            }
        }
        log.info("Saved \(saved.count) files, \(sizeText(saved.bytes)). \(failures.count) couldn’t be saved.")
        if missing.count > files.count { log.info("\(missing.count - files.count) more are missing, and left for the next backup.") }
        try checkFailures()
    }

    /// A file can be gone because its item was deleted or edited meanwhile. That isn't a failure.
    private func checkFailures() throws {
        guard !failures.isEmpty else { return }
        log.info("Reading iCloud’s list again, to see whether the \(failures.count) files are still needed.")
        let now = Set(BackupPlan(library: try CloudLibrary(library: options.library, temporary: options.temporary), folder: nil).files.map(\.id))
        for index in failures.indices {
            failures[index].isGone = !now.contains(failures[index].file.id)
            log.info("\(about(failures[index].file)): \(failures[index].isGone ? "no longer needed, because its item changed during the backup" : "still needed").")
        }
        let count = failures.count { !$0.isGone }
        if count > 0, problem == nil { problem = count == 1 ? "1 file couldn’t be saved." : "\(count) files couldn’t be saved." }
    }

    // MARK: 6

    private func writeLists() async throws {
        try await begin(.writeLists)
        let bundle = Bundle.module
        for document in BackupStore.documents {
            guard let url = bundle.url(forResource: document, withExtension: nil, subdirectory: "Resources") else {
                throw BackupStop("\(document) is missing from the app.")
            }
            let data = try Data(contentsOf: url)
            if try store.exists(document), try store.read(document) == data {
                log.detail("\(document) is up to date.")
            } else {
                try store.replace(document, with: data)
                log.info("Wrote \(document).")
            }
        }

        let own = "database/\(name)"
        try store.createFolder(own)
        for file in databaseFiles {
            try store.copy(file, to: "\(own)/\(file.lastPathComponent)")
            log.info("Saved \(own)/\(file.lastPathComponent), \(sizeText(size(file))).")
        }
        let present = plan.files.filter { paths[$0.id] != nil }
        try writeList(BackupLists.savedRows(present, paths: paths), to: "\(own)/\(BackupRecords.filesName)")
        if !plan.difference!.notRecorded.isEmpty {
            try writeList(BackupLists.archiveRows(plan.difference!.notRecorded), to: "\(own)/\(BackupRecords.notRecordedName)")
        }
        try writeList(missingRows(), to: "\(own)/\(BackupRecords.missingName)")
    }

    private func writeList(_ rows: [[String]], to path: String) throws {
        try store.write(Data(BackupLists.csv(rows).utf8), to: path)
        log.info("Wrote \(path) with \(rows.count - 1) rows.")
    }

    private func missingRows() -> [[String]] {
        let reasons = Dictionary(failures.map { ($0.file.id, $0.isGone ? "changed during the backup" : $0.reason) }) { first, _ in first }
        let missing = plan.files.filter { paths[$0.id] == nil }.flatMap { file in
            file.items.map { ($0, file.file, reasons[file.id] ?? "left for the next backup") }
        }
        let skipped = library.items.filter { !$0.isVisible }.flatMap { item in
            item.files.filter { paths[$0.fingerprint] == nil || !plan.contains($0.fingerprint) }
                .map { (item, $0, item.isDeleted ? "Recently Deleted" : "Hidden") }
        }
        return BackupLists.missingRows(missing + skipped)
    }

    // MARK: 7

    private func archive() async throws {
        try await begin(.archive)
        if let problem { return log.warning("Skipped, so nothing was moved. \(problem)") }
        let files = plan.difference!.toArchive
        if files.isEmpty { return log.info("Every saved file is still used.") }
        let own = "archive/\(name)"
        func fileName(_ file: BackupPlan.ArchivedFile) -> String { (file.path as NSString).lastPathComponent }
        try store.createFolder(own)
        // First, so that the list is there even if the moves are interrupted.
        try writeList(BackupLists.archiveRows(files, name: fileName), to: "\(own)/\(BackupRecords.archivedName)")
        progress.totalFileCount = files.count
        for file in files {
            try await checkpoint()
            let target = "\(own)/\(fileName(file))"
            log.info("Archiving \(about(file)), reason: \(file.reason.listName).")
            try store.move(file.path, to: target)
            log.info("Archived as \(target).")
            paths[file.fingerprint] = nil
            archived += 1
            progress.fileCount += 1
            run.report(progress)
        }
    }

    // MARK: 8

    private func cleanUp() async throws {
        try await begin(.cleanUp)
        if let problem { return log.warning("Skipped, so nothing was removed. \(problem)") }
        let calendar = Calendar(identifier: .gregorian)
        let now = options.now()
        try await removeOldFolders(in: "archive", before: calendar.date(byAdding: .year, value: -1, to: now)!, limit: "1 year") {
            $0 == BackupRecords.archivedName || Fingerprint(fileName: $0) != nil
        }
        // The newest complete one before this run stays, however old: this run isn't complete yet.
        try await removeOldFolders(in: "database", before: calendar.date(byAdding: .year, value: -2, to: now)!, limit: "2 years", except: previous?.run) {
            [BackupRecords.databaseName, BackupRecords.databaseName + "-wal", BackupRecords.filesName, BackupRecords.missingName,
             BackupRecords.notRecordedName, BackupRecords.completeName].contains($0)
        }
    }

    private func removeOldFolders(
        in parent: String, before limitDate: Date, limit: String, except kept: RunName? = nil, isOwn: (String) -> Bool
    ) async throws {
        var count = 0
        for entry in try store.names(in: parent) where !entry.hasPrefix(".") {
            try await checkpoint()
            let path = "\(parent)/\(entry)"
            guard let run = RunName(entry) else {
                log.warning("Left \(path) alone, because its name isn’t that of a backup.")
                continue
            }
            guard run.date < limitDate else {
                log.detail("Keeping \(path), which isn’t older than \(limit).")
                continue
            }
            if run == kept {
                log.info("Keeping \(path), the last complete one.")
                continue
            }
            let isFolder: Bool
            do { isFolder = try store.isFolder(path) } catch {
                log.warning("Left \(path) alone. \(describe(error))")
                continue
            }
            guard isFolder else {
                log.warning("Left \(path) alone, because it isn’t a folder.")
                continue
            }
            let names = try store.names(in: path)
            let others = names.filter { !isOwn($0) && $0 != ".DS_Store" && !$0.hasPrefix("._") }
            guard others.isEmpty else {
                log.warning("Left \(path) alone, because the backup didn’t make everything in it: \(others.prefix(5).joined(separator: ", ")).")
                continue
            }
            log.info("Removing \(path) with \(names.count) files for good, because it is older than \(limit).")
            // The marks of a finished run go first, so that one that is half removed doesn't look complete.
            for name in names.sorted(by: { ($0 != BackupRecords.completeName ? 1 : 0) < ($1 != BackupRecords.completeName ? 1 : 0) }) {
                try await checkpoint()
                log.info("Removing \(path)/\(name).")
                try store.remove("\(path)/\(name)")
                log.info("Removed \(path)/\(name).")
                removed += 1
            }
            try store.removeEmptyFolder(path)
            log.info("Removed \(path).")
            count += 1
        }
        log.info("Removed \(count) folders from “\(parent)”.")
    }

    // MARK: 9

    private func finish() async throws {
        try await begin(.finish)
        if let problem { return log.warning("Not marked as complete. \(problem)") }
        let missing = plan.files.filter { paths[$0.id] == nil }
        let gone = Set(failures.filter(\.isGone).map(\.file.id))
        guard missing.allSatisfy({ gone.contains($0.id) }) else { throw BackupStop("Files are still missing, so the backup isn’t complete.") }
        let total = FileTotal(plan.files.filter { paths[$0.id] != nil })
        let text = """
            Backup \(name) is complete.
            finished: \(options.now().formatted(.iso8601))
            visible items: \(plan.visibleItemCount)
            hidden items skipped: \(plan.hiddenItemCount)
            deleted items skipped: \(plan.deletedItemCount)
            files: \(total.count)
            bytes: \(total.bytes)

            """
        try store.write(Data(text.utf8), to: "database/\(name)/\(BackupRecords.completeName)")
        log.info("Wrote database/\(name)/\(BackupRecords.completeName). The backup is complete.")
    }

    // MARK: - The end

    func summarize(_ outcome: BackupOutcome, seconds: Double) {
        endStep()
        let result = switch outcome {
        case .complete: "complete"
        case .incomplete(let why): "not complete. \(why)"
        case .stopped: "stopped, not complete"
        case .failed(let why): "failed, not complete. \(why)"
        }
        log.info("Summary: \(saved.count) files saved (\(sizeText(saved.bytes))), \(broughtBack) brought back, \(archived) archived, \(removed) old files removed, \(failures.count) not saved.")
        for failure in failures { log.warning("Not saved: \(about(failure.file)). \(failure.isGone ? "No longer needed." : failure.reason)") }
        log.info("Warnings: \(log.count(.warning)). Errors: \(log.count(.error)). Duration: \(durationText(seconds)).")
        log.info("Result: \(result)")
        mirrorLog()
    }
}

extension BackupPlan {
    fileprivate func contains(_ fingerprint: Fingerprint) -> Bool { keptFingerprints.contains(fingerprint) }
}

// MARK: - One file

private enum SaveResult: Sendable {
    case saved(BackupPlan.File, path: String, bytes: Int)
    case failed(BackupPlan.File, String)
}

/// Fetches one file, checks it and saves it. Everything it does goes in the log.
private struct SaveWorker: Sendable {
    let file: BackupPlan.File
    let label: String
    let about: String
    let request: FileRequest
    let isLocal: Bool
    let log: BackupLog
    let store: BackupStore
    let source: any FileSource
    let options: BackupOptions
    let staging: URL

    /// Throws only what should end the whole run.
    func save() async throws -> SaveResult {
        log.info("\(label): \(about), \(isLocal ? "on this Mac" : "only in iCloud").")
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                return try await tryOnce()
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                let problem = describe(error)
                if !store.isConnected { throw BackupStop("The backup folder isn’t there any more. Was the NAS disconnected? \(problem)") }
                if isOutOfSpace(error) { throw BackupStop("A disk is full. \(problem)") }
                if let stop = error as? MacIsFull { throw BackupStop(stop.message) }
                guard !(error is FileNotAvailable), !(error is BackupStore.Failure), attempt < options.retryWaits.count else {
                    log.warning("\(label): not saved after \(attempt + 1) tries. \(problem)")
                    return .failed(file, problem)
                }
                let wait = options.retryWaits[attempt]
                attempt += 1
                log.warning("\(label): try \(attempt) failed. \(problem) Trying again in \(durationText(wait)).")
                try await Task.sleep(for: .seconds(wait))
            }
        }
    }

    private struct MacIsFull: Error { let message: String }

    private func isOutOfSpace(_ error: any Error) -> Bool {
        var next: NSError? = error as NSError
        while let error = next {
            if error.domain == NSPOSIXErrorDomain && [Int(ENOSPC), Int(EDQUOT)].contains(error.code)
                || error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError { return true }
            next = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    private func tryOnce() async throws -> SaveResult {
        if let free = options.freeBytes(staging), free < options.minimumFreeBytes + (file.size ?? 0) {
            throw MacIsFull(message: "This Mac has only \(sizeText(free)) free, and \(sizeText(options.minimumFreeBytes)) should stay free. Free up space and start again.")
        }
        let candidates = try await source.candidates(for: request)
        guard !candidates.isEmpty else { throw FileNotAvailable("Photos has no such file for this item.") }
        var found: [String] = []
        for candidate in candidates {
            try Task.checkCancellation()
            let copy = staging.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: copy) }
            let start = ContinuousClock.now
            log.detail("\(label): getting \(candidate.description).")
            try await candidate.fetch(copy)
            let bytes = (try FileManager.default.attributesOfItem(atPath: copy.path(percentEncoded: false)))[.size] as? Int ?? 0
            log.info("\(label): got \(bytes) bytes in \(seconds(since: start))\(speed(bytes, since: start)).")
            let actual = try Fingerprint(contentsOf: copy)
            guard actual == file.id else {
                log.warning("\(label): expected fingerprint \(file.id.rawValue), got \(actual.rawValue). Not this file.")
                found.append(actual.rawValue)
                continue
            }
            log.info("\(label): expected fingerprint \(file.id.rawValue), got the same.")
            let path = BackupLists.path(for: file.file)
            let copyStart = ContinuousClock.now
            log.detail("\(label): copying to \(path).")
            try store.createFolder("files/\(file.id.folder)")
            try store.add(copy, as: path, fingerprint: file.id)
            log.info("\(label): saved as \(path) in \(seconds(since: copyStart)). The saved copy has the same fingerprint.")
            return .saved(file, path: path, bytes: bytes)
        }
        throw BackupStop("No file from Photos has the expected fingerprint. Got \(found.joined(separator: ", ")).")
    }

    private func seconds(since start: ContinuousClock.Instant) -> String { durationText((ContinuousClock.now - start) / .seconds(1)) }

    private func speed(_ bytes: Int, since start: ContinuousClock.Instant) -> String {
        let seconds = (ContinuousClock.now - start) / .seconds(1)
        return seconds > 0.1 ? ", \(sizeText(Int(Double(bytes) / seconds))) per second" : ""
    }
}

/// Holds files between Photos and the backup. Removed when this is released.
private final class StagingFolder {
    let url: URL
    private static let prefix = "PhotosLibraryTools-files-"

    init(in temporary: URL) throws {
        let files = FileManager.default
        // Left by a crash. Ones in use change all the time.
        for name in try files.contentsOfDirectory(atPath: temporary.path(percentEncoded: false)) where name.hasPrefix(Self.prefix) {
            let old = temporary.appending(path: name)
            let date = (try? files.attributesOfItem(atPath: old.path(percentEncoded: false)))?[.modificationDate] as? Date
            if let date, date.timeIntervalSinceNow < -86_400 { try? files.removeItem(at: old) }
        }
        url = temporary.appending(path: Self.prefix + UUID().uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}
