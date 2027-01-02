import Foundation
import Testing
@testable import LibraryBackup

@Test func namesFilesByFingerprint() throws {
    let value = "AZ/+Bk6yNfT1vXw4HmQs+DpLu/Ec"
    let fingerprint = try #require(Fingerprint(value))
    #expect(fingerprint.fileStem == "AZ_-Bk6yNfT1vXw4HmQs-DpLu_Ec")
    #expect(fingerprint.folder == "_-")
    #expect(Fingerprint(fileName: fingerprint.fileStem + ".mov") == fingerprint)
    #expect(print("AWkQ7vN2xLr8bTz4YcHs9PdE1mFa").folder == "kq")
    for bad in ["AWkQ.heic", "AWkQ7vN2xLr8bTz4YcHs9PdE1mFa", "AWkQ7vN2xLr8bTz4YcHs9PdE1mFa.heic.partial",
                "AWkQ7vN2xLr8bTz4YcHs9PdE1m+a.heic", "AWkQ7vN2xLr8bTz4YcHs9PdE1m a.heic"] {
        #expect(Fingerprint(fileName: bad) == nil, "\(bad)")
    }
}

@Test func findsSavedFilesWithSlashesAndPluses() throws {
    let value = "AB/+Bk6yNfT1vXw4HmQs+DpLu/Ec"
    let demo = try Demo([DemoItem("one", [.init(type: 1, fingerprint: value)])])
    try demo.addToBackup(["files/_-/AB_-Bk6yNfT1vXw4HmQs-DpLu_Ec.heic"])
    let difference = try #require(try demo.plan().difference)
    #expect(difference.saved.count == 1 && difference.toSave.isEmpty && difference.toArchive.isEmpty)
}

@Test func comparesWithTheBackup() throws {
    let demo = try Demo([
        DemoItem(fp("new")), DemoItem(fp("saved")), DemoItem(fp("recovered")),
        DemoItem(fp("hidden")) { $0.hidden = true }, DemoItem(fp("deleted")) { $0.deleted = true },
        // Hidden in one item, deleted in the other.
        DemoItem(fp("either")) { $0.hidden = true }, DemoItem(fp("either")) { $0.deleted = true },
        // Shared with a visible item, so it stays.
        DemoItem(fp("saved")) { $0.deleted = true },
        DemoItem(fp("edited")) { item in
            item.id = "edited"
            item.edited = true
            item.files = [.init(type: 2, fingerprint: fp("newedit")), .init(type: 15, fingerprint: fp("base"))]
        },
        DemoItem(fp("reverted")) { $0.id = "reverted" },
    ], unusedOriginals: [DemoItem(fp("unused"))])
    let gone = ["hidden", "deleted", "either", "unused", "base", "oldedit", "revertededit", "purged", "stranger"]
    try demo.addToBackup((gone + ["saved", "edited", "newedit", "reverted"]).map { path(fp($0)) } + [
        "archive/2027-01-10_2100/\(fp("recovered")).heic", "archive/2027-01-17_2100/\(fp("recovered")).heic",
        "archive/2027-01-10_2100/\(fp("longgone")).heic", "archive/2027-01-10_2100/archived.csv",
        "database/2027-01-17_2100/files.csv", "README.md",
    ])
    let plan = try demo.plan(known: [
        print(fp("oldedit")): .init(kind: .editedPhoto, itemID: "edited"),
        print(fp("revertededit")): .init(kind: .editedVideo, itemID: "reverted"),
        print(fp("purged")): .init(kind: .original, itemID: "no longer there"),
    ])
    let difference = try #require(plan.difference)
    #expect(difference.toSave.map(\.id.rawValue) == [fp("new")])
    #expect(difference.fromArchive.map(\.id.rawValue) == [fp("recovered")])
    #expect(Set(difference.saved.map(\.id.rawValue)) == [fp("saved"), fp("edited"), fp("newedit"), fp("reverted")])
    #expect(Dictionary(uniqueKeysWithValues: difference.toArchive.map { ($0.fingerprint.rawValue, $0.reason) }) == [
        fp("oldedit"): .editReplaced, fp("revertededit"): .editReverted, fp("purged"): .deleted,
    ])
    // No earlier backup recorded these.
    #expect(Dictionary(uniqueKeysWithValues: difference.notRecorded.map { ($0.fingerprint.rawValue, $0.reason) }) == [
        fp("hidden"): .hidden, fp("deleted"): .deleted, fp("either"): .hidden, fp("unused"): .deleted,
        fp("base"): .editReplaced, fp("stranger"): .unknown,
    ])
    #expect(try demo.readBackup().archived[print(fp("recovered"))] == "archive/2027-01-17_2100/\(fp("recovered")).heic")
}

@Test func doesNotCountFilesInTheWrongPlaceAsSaved() throws {
    let demo = try Demo([DemoItem(fp("a")), DemoItem(fp("b"))])
    try demo.addToBackup(["files/zz/\(fp("a")).heic", path(fp("b"), "heic.partial"), "files/stray.txt",
                          "files/kq/.DS_Store", "files/kq/@eaDir/x", "files/.DS_Store"])
    #expect(try demo.readBackup().unexpected.count == 3)
    #expect(try demo.plan().difference?.toSave.count == 2)
}

@Test func tellsAMissingFolderAndAMissingNASFromAnEmptyBackup() throws {
    let demo = try Demo([DemoItem(fp("a"))])
    #expect(try BackupFolder.read(demo.backup) == .notCreated)
    #expect(!FileManager.default.fileExists(atPath: demo.backup.path(percentEncoded: false)))
    #expect(try BackupFolder.read(URL(filePath: "/Volumes/No Such NAS/Photos/Backup")) == .notReachable(volume: "No Such NAS"))
    try demo.addToBackup([])
    #expect(try BackupFolder.read(demo.backup) == .ready(BackupFolder()))
    // Without a folder to compare with, nothing is claimed about what is saved.
    #expect(BackupPlan(library: try demo.read(), folder: nil).difference == nil)
}

@Test func failsIfPartOfTheBackupCannotBeListed() throws {
    let demo = try Demo([DemoItem(fp("a"))])
    try demo.addToBackup([path(fp("a"))])
    let folder = demo.backup.appending(path: "files/kq").path(percentEncoded: false)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
    guard case .unreadable = try BackupFolder.read(demo.backup) else {
        Issue.record("Read a folder it can't list")
        return
    }
}

@Test func warnsBeforeALargeArchiveOrAShrunkenLibrary() throws {
    let demo = try Demo([DemoItem(fp("keep"))])
    try demo.addToBackup((0..<200).map { path(fp("\($0)")) })
    let library = try demo.read()
    let known = Dictionary(uniqueKeysWithValues: ((0..<200).map { "\($0)" } + ["onemore"]).map {
        (print(fp($0)), BackupPlan.KnownFile(kind: .original, itemID: "gone"))
    })
    func warnings(before: Int?) throws -> [BackupPlan.Warning] {
        BackupPlan(library: library, folder: try demo.readBackup(), known: known).warnings(library: library, before: before)
    }
    #expect(try warnings(before: nil) == [])
    try demo.addToBackup([path(fp("onemore"))])
    #expect(try warnings(before: 1) == [.largeArchive(201)])
    #expect(try warnings(before: 100) == [.largeArchive(201), .fewerItems(now: 1, before: 100)])
}

// MARK: - Lists

@Test func savesTheListsOutsideTheLibraryAndTheBackup() throws {
    let demo = try Demo([DemoItem(fp("a")) { $0.name = "One, \"two\".HEIC" }, DemoItem(fp("a")), DemoItem(fp("gone")) { $0.deleted = true }])
    try demo.addToBackup([path(fp("gone"))])
    let plan = try demo.plan(known: [print(fp("gone")): .init(kind: .original, itemID: "")])
    func save(in folder: URL) throws -> URL {
        try BackupLists.save(plan, local: [print(fp("a"))], in: folder, library: demo.library, backup: demo.backup)
    }
    #expect(throws: BackupLists.SaveError.insideLibrary) { try save(in: demo.library.appending(path: "database")) }
    #expect(throws: BackupLists.SaveError.insideBackup) { try save(in: demo.backup) }
    let folder = try save(in: demo.root)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
        == ["already-saved.csv", "back-from-archive.csv", "not-recorded.csv", "to-archive.csv", "to-save.csv", "wrong-size.csv"])
    let saved = try String(contentsOf: folder.appending(path: "to-save.csv"), encoding: .utf8).components(separatedBy: "\r\n")
    #expect(saved.count == 4) // The header, a row for each item and the end.
    #expect(saved[1].hasPrefix("\"One, \"\"two\"\".HEIC\",2026-05-09 "))
    #expect(saved[1].contains(",original,files/kq/\(fp("a")).heic,100,") && saved[1].hasSuffix(",\(fp("a")),yes"))
    let archive = try String(contentsOf: folder.appending(path: "to-archive.csv"), encoding: .utf8)
    #expect(archive.contains(",\(fp("gone")),deleted,2026-05-10"))
}
