import Foundation
import Testing
@testable import LibraryBackup

/// Made-up contents and their real fingerprint.
private func contents(_ name: String) -> Data { Data("contents of \(name)".utf8) }

private func real(_ name: String) throws -> String {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try contents(name).write(to: file)
    return try Fingerprint(contentsOf: file).rawValue
}

private func item(_ name: String, edit: String? = nil, _ change: (inout DemoItem) -> Void = { _ in }) throws -> DemoItem {
    func file(_ type: Int, _ name: String) throws -> DemoFile {
        DemoFile(type: type, fingerprint: try real(name), size: contents(name).count)
    }
    var item = DemoItem(name, [try file(1, name)])
    (item.id, item.name) = ("item \(name)", "\(name).HEIC")
    if let edit { (item.edited, item.files) = (true, [try file(2, edit)]) }
    change(&item)
    return item
}

private struct FakePhotos: FileSource {
    /// By fingerprint.
    var files: [String: Data] = [:]
    var onFetch: @Sendable () throws -> Void = {}

    init(_ names: String...) throws { for name in names { files[try real(name)] = contents(name) } }

    func prepare() async throws -> [String] { ["Made-up photos."] }

    func candidates(for request: FileRequest) async throws -> [FileCandidate] {
        guard let data = files[request.file.fingerprint.rawValue] else { return [] }
        return [FileCandidate(description: "made-up file") { [onFetch] url in
            try onFetch()
            try data.write(to: url)
        }]
    }
}

/// A backup folder that several made-up states of a library are backed up to, one after the other.
private final class Backups {
    let root = FileManager.default.temporaryDirectory.appending(path: "LibraryBackupRuns-" + UUID().uuidString)
    var folder: URL { root.appending(path: "Backup") }
    var logs: URL { root.appending(path: "Logs") }
    private(set) var log = ""
    private(set) var name = ""

    init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: root) }

    func run(_ items: [DemoItem], _ source: FakePhotos, date: String = "2027-01-10_2100", answer: BackupAnswer = .stop,
             _ change: (inout BackupOptions) -> Void = { _ in }) async throws -> BackupOutcome {
        let demo = try Demo(items)
        try demo.createPhotosDatabase("""
            CREATE TABLE ZINTERNALRESOURCE (ZFINGERPRINT TEXT, ZLOCALAVAILABILITY INTEGER, ZDATASTORESUBTYPE INTEGER);
            CREATE TABLE ZASSET (ZCLOUDASSETGUID TEXT, ZUUID TEXT);
            """)
        var options = BackupOptions(library: demo.library, folder: folder, logFolder: logs)
        options.temporary = demo.temporary
        (options.retryWaits, options.minimumFreeBytes) = ([0], 0)
        let now = try #require(RunName(date)).date
        options.now = { now }
        change(&options)
        let run = try BackupRun(options, source: source, isPhotosOpen: { false }, ask: { _ in answer })
        let outcome = await run.run()
        name = run.name.description
        log = try String(contentsOf: run.log.url, encoding: .utf8)
        #expect(try FileManager.default.contentsOfDirectory(atPath: demo.temporary.path(percentEncoded: false)) == [])
        #expect(!exists(BackupStore.lockName))
        return outcome
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: path).path(percentEncoded: false)) }
    func text(_ path: String) throws -> String { try String(contentsOf: folder.appending(path: path), encoding: .utf8) }
    func path(_ name: String) throws -> String { LibraryBackupTests.path(try real(name)) }
    func archived(_ name: String, in run: String) throws -> String { "archive/\(run)/\(print(try real(name)).fileStem).heic" }

    func put(_ data: Data, at path: String) throws {
        let file = folder.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }
}

@Test func savesEverythingAndThenHasNothingToDo() async throws {
    let backups = try Backups()
    let items = [try item("a", edit: "a edited"), try item("b"), try item("b") { $0.id = "copy of b" }, try item("secret") { $0.hidden = true }]
    let source = try FakePhotos("a", "a edited", "b", "secret")
    #expect(try await backups.run(items, source) == .complete)
    for name in ["a", "a edited", "b"] {
        #expect(try Data(contentsOf: backups.folder.appending(path: backups.path(name))) == contents(name))
    }
    #expect(!backups.exists(try backups.path("secret")))
    let own = "database/2027-01-10_2100"
    #expect(backups.exists("\(own)/store.cloudphotodb"))
    #expect(try backups.text("\(own)/files.csv").components(separatedBy: "\r\n").count == 6) // Two rows for the shared file.
    #expect(try backups.text("\(own)/missing.csv").contains("secret.HEIC"))
    #expect(try backups.text("\(own)/missing.csv").contains(",Hidden\r\n"))
    #expect(try backups.text("\(own)/complete.txt").contains("visible items: 3\n"))
    for document in BackupStore.documents { #expect(try !backups.text(document).isEmpty) }
    #expect(try backups.text("logs/2027-01-10_2100.log") == backups.log)
    for step in BackupStep.allCases { #expect(backups.log.contains("Step \(step.rawValue) of 9, \(step.name), started.")) }
    #expect(backups.log.contains("expected fingerprint \(try real("a")), got the same"))

    // The source has nothing now, so nothing may be fetched.
    #expect(try await backups.run(items, FakePhotos(), date: "2027-01-11_2100") == .complete)
    #expect(backups.log.contains("No file is missing."))
    #expect(!backups.exists("archive"))
}

@Test func archivesWhatIsGoneAndBringsItBack() async throws {
    let backups = try Backups()
    let all = try FakePhotos("a", "edit 1", "edit 2", "deleted", "hidden", "shared", "reverted", "old edit")
    let shared = try item("shared")
    #expect(try await backups.run([
        item("a", edit: "edit 1"), item("deleted"), item("hidden"), shared, item("shared") { $0.id = "other" }, item("reverted", edit: "old edit"),
    ], all) == .complete)
    let later = [
        try item("a", edit: "edit 2"), try item("deleted") { $0.deleted = true }, try item("hidden") { $0.hidden = true },
        shared, try item("shared") { ($0.id, $0.deleted) = ("other", true) }, try item("reverted"),
    ]
    #expect(try await backups.run(later, all, date: "2027-01-17_2100", answer: .goOn) == .complete)
    for name in ["edit 1", "deleted", "hidden", "old edit"] {
        #expect(!backups.exists(try backups.path(name)))
        #expect(backups.exists(try backups.archived(name, in: "2027-01-17_2100")))
    }
    for name in ["a", "edit 2", "shared", "reverted"] { #expect(backups.exists(try backups.path(name))) }
    let list = try backups.text("archive/2027-01-17_2100/archived.csv")
    for reason in ["deleted", "hidden", "replaced edit", "reverted edit"] { #expect(list.contains(",\(reason),"), "\(reason)") }

    // Recovered and unhidden, without fetching them.
    #expect(try await backups.run([try item("a", edit: "edit 2"), try item("deleted"), try item("hidden"), shared, try item("reverted")],
                                  FakePhotos(), date: "2027-01-24_2100") == .complete)
    for name in ["deleted", "hidden"] {
        #expect(backups.exists(try backups.path(name)))
        #expect(!backups.exists(try backups.archived(name, in: "2027-01-17_2100")))
    }
}

@Test func archivesAndRemovesNothingUnlessEverythingIsSaved() async throws {
    let backups = try Backups()
    #expect(try await backups.run([item("a"), item("b")], FakePhotos("a", "b")) == .complete)
    try backups.put(Data(), at: "archive/2020-01-01_2100/archived.csv")
    var source = try FakePhotos("new", "wrong")
    source.files[try real("wrong")] = Data("something else".utf8)
    let items = [try item("a"), try item("new"), try item("wrong"), try item("nowhere")]
    #expect(try await backups.run(items, source, date: "2027-01-17_2100") == .incomplete("2 files couldn’t be saved."))
    #expect(try backups.exists(backups.path("new")))
    #expect(try !backups.exists(backups.path("wrong")))
    #expect(try backups.exists(backups.path("b")))
    #expect(backups.exists("archive/2020-01-01_2100/archived.csv"))
    #expect(!backups.exists("database/2027-01-17_2100/complete.txt"))
    #expect(try backups.text("database/2027-01-17_2100/missing.csv").contains("nowhere.HEIC"))
    #expect(backups.log.contains("expected fingerprint \(try real("wrong")), got "))

    // A trial that could save everything still doesn't count.
    #expect(try await backups.run([item("a")], source, date: "2027-01-18_2100") { $0.limit = 5 } == .incomplete("This was a trial."))
    #expect(backups.exists(try backups.path("b")))
}

@Test func acceptsFilesThatSomethingElsePutThere() async throws {
    let backups = try Backups()
    try backups.put(contents("a"), at: try backups.path("a"))
    try backups.put(contents("stranger"), at: try backups.path("stranger"))
    try backups.put(Data(), at: "files/zz/notes.tmp")
    #expect(try await backups.run([item("a")], FakePhotos()) == .complete)
    #expect(try backups.exists(backups.path("stranger")))
    #expect(!backups.exists("archive"))
    #expect(backups.exists("files/zz/notes.tmp"))
    #expect(try backups.text("database/2027-01-10_2100/not-recorded.csv").contains(try real("stranger")))
    #expect(backups.log.contains("Ignoring files/zz/notes.tmp"))

    // Half copied: not saved, and not replaced either.
    try backups.put(Data("half".utf8), at: try backups.path("b"))
    #expect(try await backups.run([item("a"), item("b")], FakePhotos("b"), date: "2027-01-11_2100")
        == .incomplete("1 files in the backup have the wrong size."))
    #expect(try backups.text(backups.path("b")) == "half")
}

@Test func asksBeforeALargeArchiveOrWithFarFewerItems() async throws {
    let backups = try Backups()
    let names = (0..<202).map { "photo \($0)" }
    var source = try FakePhotos("keep")
    for name in names { source.files[try real(name)] = contents(name) }
    #expect(try await backups.run([item("keep")] + names.map { try item($0) }, source) == .complete)
    let rest = [try item("keep")]
    #expect(try await backups.run(rest, source, date: "2027-01-11_2100", answer: .stop) == .stopped)
    #expect(backups.log.contains("202 files would move to the archive") && backups.log.contains("Answer: stop."))
    #expect(try await backups.run(rest, source, date: "2027-01-12_2100", answer: .saveOnly) == .incomplete("You chose to only save new files."))
    #expect(!backups.exists("archive"))
    #expect(try await backups.run(rest, source, date: "2027-01-13_2100", answer: .goOn) == .complete)
    #expect(backups.exists(try backups.archived(names[0], in: "2027-01-13_2100")))
    #expect(backups.log.contains("the last complete backup had 203"))
}

@Test func removesOnlyItsOwnOldFolders() async throws {
    let backups = try Backups()
    let data = Data("x".utf8)
    let file = "\(fp("old")).heic"
    for path in ["archive/2026-01-09_2100/\(file)", "archive/2026-01-09_2100/archived.csv", "archive/2026-01-11_2100/\(file)",
                 "archive/2025-01-01_2100/holiday.txt", "archive/old stuff/\(file)", "archive/2025-13-01_2100/\(file)",
                 "database/2025-01-09_2100/files.csv", "database/2025-01-11_2100/files.csv"] { try backups.put(data, at: path) }
    let elsewhere = backups.root.appending(path: "elsewhere")
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    try data.write(to: elsewhere.appending(path: file))
    try FileManager.default.createSymbolicLink(at: backups.folder.appending(path: "archive/2024-01-01_2100"), withDestinationURL: elsewhere)
    #expect(try await backups.run([item("a")], FakePhotos("a")) == .complete)
    #expect(!backups.exists("archive/2026-01-09_2100") && !backups.exists("database/2025-01-09_2100"))
    for path in ["archive/2026-01-11_2100/\(file)", "archive/2025-01-01_2100/holiday.txt", "archive/old stuff/\(file)",
                 "archive/2025-13-01_2100/\(file)", "database/2025-01-11_2100/files.csv"] { #expect(backups.exists(path), "\(path)") }
    #expect(FileManager.default.fileExists(atPath: elsewhere.appending(path: file).path(percentEncoded: false)))
    #expect(backups.log.contains("Removed archive/2026-01-09_2100/\(file)."))
}

@Test func keepsTheLastCompleteDatabaseHoweverOld() async throws {
    let backups = try Backups()
    #expect(try await backups.run([item("a")], FakePhotos("a"), date: "2024-01-10_2100") == .complete)
    #expect(try await backups.run([item("a")], FakePhotos()) == .complete)
    #expect(backups.exists("database/2024-01-10_2100/complete.txt"))
}

@Test func stopsIfTheBackupFolderGoesAwayAndContinuesLater() async throws {
    let backups = try Backups()
    let items = try ["a", "b", "c"].map { try item($0) }
    var source = try FakePhotos("a", "b", "c")
    let (folder, away) = (backups.folder, backups.root.appending(path: "Away"))
    let count = Counter()
    source.onFetch = { if count.next() == 2 { try FileManager.default.moveItem(at: folder, to: away) } }
    guard case .failed(let why) = try await backups.run(items, source, { $0.workerCount = 1 }) else {
        Issue.record("Went on without the folder")
        return
    }
    #expect(why.contains("isn’t there any more") && backups.log.contains("Result: failed"))
    #expect(!FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))

    // Back again, with the lock and a half-copied file, as after a crash of an app that is gone.
    try FileManager.default.moveItem(at: away, to: folder)
    try backups.put(Data("\(ProcessInfo.processInfo.hostName)\n99999999\nold\n".utf8), at: BackupStore.lockName)
    let unfinished = BackupStore.unfinishedPath(try backups.path("b"))
    try backups.put(Data("ha".utf8), at: unfinished)
    source.onFetch = {}
    #expect(try await backups.run(items, source, date: "2027-01-10_2200") == .complete)
    #expect(!backups.exists(unfinished))
    #expect(try backups.exists(backups.path("b")))
    #expect(backups.log.contains("File 1 of 2")) // The first was saved before.
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
}

@Test func refusesToStartWhenItIsNotSafe() async throws {
    let backups = try Backups()
    let items = [try item("a")]
    func failure(_ outcome: BackupOutcome) -> String { if case .failed(let why) = outcome { why } else { "\(outcome)" } }
    #expect(failure(try await backups.run(items, FakePhotos("a")) { $0.freeBytes = { _ in 5 } }).contains("is needed"))
    #expect(failure(try await backups.run(items, FakePhotos("a"), date: "2027-01-10_2101") { $0.folder = URL(filePath: "/Volumes/No Such NAS/Backup") })
        .contains("isn’t connected"))
    #expect(try await backups.run(items, FakePhotos("a"), date: "2028-01-01_2100") == .complete)
    #expect(failure(try await backups.run(items, FakePhotos("a"))).contains("in the future"))
}

@Test func storeStaysInsideTheBackupFolder() throws {
    let backups = try Backups()
    #expect(throws: BackupStore.Failure.insideLibrary) { try BackupStore(backups.root.appending(path: "Photos Library.photoslibrary/Backup")) }
    let store = try BackupStore(backups.folder)
    for path in ["../x", "files/../../x", "/etc/x", "files//x", "other/x", "x", "", "files/./x"] {
        #expect(throws: BackupStore.Failure.outside(path)) { try store.write(Data(), to: path) }
    }
    try store.createFolder("files/ab")
    try store.write(Data("1".utf8), to: "files/ab/1")
    try store.write(Data("2".utf8), to: "files/ab/2")
    #expect(throws: BackupStore.Failure.exists("files/ab/1")) { try store.write(Data(), to: "files/ab/1") }
    #expect(throws: BackupStore.Failure.exists("files/ab/1")) { try store.move("files/ab/2", to: "files/ab/1") }
    #expect(throws: BackupStore.Failure.notEmpty("files/ab")) { try store.removeEmptyFolder("files/ab") }
    try FileManager.default.createSymbolicLink(at: backups.folder.appending(path: "files/cd"), withDestinationURL: backups.root)
    #expect(throws: BackupStore.Failure.link("files/cd/x")) { try store.write(Data(), to: "files/cd/x") }
}
