import Foundation
import Testing
@testable import LibraryBackup

private func plan(_ items: [DemoItem]) throws -> BackupPlan {
    try BackupPlan(library: Demo(items).read(), folder: nil)
}

private func kept(_ plan: BackupPlan) -> [String: FileKind] {
    Dictionary(uniqueKeysWithValues: plan.files.map { ($0.id.rawValue, $0.file.kind) })
}

@Test func keepsTheFilesOfEveryKindAndNoPreviews() throws {
    let result = try plan([
        DemoItem(fp("photo"), [.init(type: 1, fingerprint: fp("photo")), .init(type: 2, fingerprint: fp("jpeg")),
                               .init(type: 5, fingerprint: fp("thumb")), .init(type: 22, fingerprint: fp("aae"))]) {
            $0.edited = true
            $0.files = [.init(type: 2, fingerprint: fp("edit")), .init(type: 15, fingerprint: fp("between")),
                        .init(type: 3, fingerprint: fp("preview"))]
        },
        DemoItem(fp("video")) {
            $0.edited = true
            $0.files = [.init(type: 16, fingerprint: fp("videoedit")), .init(type: 1, fingerprint: fp("notakind"))]
        },
        DemoItem(fp("live"), [.init(type: 1, fingerprint: fp("live")), .init(type: 18, fingerprint: fp("livevideo"))]) {
            $0.edited = true
            $0.files = [.init(type: 2, fingerprint: fp("liveedit")), .init(type: 19, fingerprint: fp("livevideoedit"))]
        },
    ])
    #expect(kept(result) == [
        fp("photo"): .original, fp("jpeg"): .fullSizeJPEG, fp("edit"): .editedPhoto,
        fp("video"): .original, fp("videoedit"): .editedVideo,
        fp("live"): .original, fp("livevideo"): .livePhotoVideo,
        fp("liveedit"): .editedPhoto, fp("livevideoedit"): .editedLivePhotoVideo,
    ])
    #expect(result.editedWithoutFileCount == 0)
}

@Test func countsASharedOriginalOnce() throws {
    let result = try plan([DemoItem(fp("a")), DemoItem(fp("a")), DemoItem(fp("b"))])
    #expect(result.files.count == 2)
    #expect(result.files.first { $0.id == print(fp("a")) }?.items.count == 2)
    #expect(FileTotal(result.files).bytes == 200)
}

@Test func countsTheSameFileInTwoOriginalsOnce() throws {
    let file = [DemoFile(type: 1, fingerprint: fp("same"))]
    #expect(try plan([DemoItem("one", file), DemoItem("two", file)]).files.count == 1)
}

@Test func skipsHiddenAndDeletedItemsUnlessAVisibleOneSharesTheFile() throws {
    let result = try plan([
        DemoItem(fp("shared")), DemoItem(fp("shared")) { $0.hidden = true }, DemoItem(fp("shared")) { $0.deleted = true },
        DemoItem(fp("hidden")) { $0.hidden = true }, DemoItem(fp("deleted")) { $0.deleted = true },
        DemoItem(fp("both")) { ($0.hidden, $0.deleted) = (true, true) },
    ])
    #expect(result.files.map(\.id.rawValue) == [fp("shared")])
    #expect(result.files[0].items.count == 1)
    #expect((result.visibleItemCount, result.hiddenItemCount, result.deletedItemCount) == (1, 2, 3))
}

@Test func keepsTheOriginalOfSlowMotionWithoutAFinishedFile() throws {
    let result = try plan([DemoItem(fp("slow")) { $0.edited = true }])
    #expect(kept(result) == [fp("slow"): .original])
    #expect(result.editedWithoutFileCount == 1)
}

@Test func countsMissingSizesApart() throws {
    let result = try plan([
        DemoItem("one", [.init(type: 1, fingerprint: fp("a"), size: nil)]),
        // The same file, with a size this time.
        DemoItem("two", [.init(type: 1, fingerprint: fp("b"), size: nil)]),
        DemoItem("three", [.init(type: 1, fingerprint: fp("b"), size: 7)]),
    ])
    let total = FileTotal(result.files)
    #expect((total.count, total.bytes, total.unknownSizeCount) == (2, 7, 1))
}

@Test func readsOnlyTheMainLibrary() throws {
    let result = try plan([DemoItem(fp("a")), DemoItem(fp("b")), DemoItem(fp("other")) { $0.scope = 5 }])
    #expect(Set(result.files.map(\.id.rawValue)) == [fp("a"), fp("b")])
}

@Test func warnsAboutFilesAndOriginalsItCannotRead() throws {
    let demo = try Demo([DemoItem("one", [.init(type: 1, fingerprint: nil)]), DemoItem("two", [.init(type: 1, fingerprint: "short")]),
                         DemoItem(fp("fine"))])
    let library = try demo.read()
    #expect((library.unreadableFileCount, library.missingOriginalCount) == (2, 2))
    #expect(BackupPlan(library: library, folder: nil).warnings(library: library, before: nil)
        == [.unreadableFiles(2), .missingOriginals(2)])
}

@Test func failsRatherThanSkippingARecordItCannotUnpack() throws {
    let demo = try Demo([DemoItem(fp("a"))], keepsOpen: true)
    try demo.run("INSERT INTO cloudCache VALUES (2, 'bad', 'CPLAssetChange', NULL, x'00')")
    #expect(throws: BackupError.self) { try demo.read() }
}

// MARK: - The copy

private func contents(_ folder: URL) throws -> [String: Data] {
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
    return try Dictionary(uniqueKeysWithValues: names.map { ($0, try Data(contentsOf: folder.appending(path: $0))) })
}

@Test func readsTheNewestChangesAndLeavesTheLibraryAlone() throws {
    let demo = try Demo([DemoItem(fp("a")), DemoItem(fp("b"))], keepsOpen: true)
    let folder = demo.database.deletingLastPathComponent()
    let before = try contents(folder)
    #expect(before["store.cloudphotodb-wal"]?.isEmpty == false)
    #expect(try demo.read().items.count == 2)
    #expect(try contents(folder) == before)
    #expect(try contents(demo.temporary).isEmpty)
}

@Test func addsNothingBesideAClosedDatabase() throws {
    let demo = try Demo([DemoItem(fp("a"))])
    let folder = demo.database.deletingLastPathComponent()
    let before = try contents(folder)
    _ = try demo.read()
    #expect(try contents(folder) == before)
}

@Test func reportsADamagedCopyAndRemovesIt() throws {
    let demo = try Demo((0..<400).map { DemoItem(fp("\($0)")) })
    let handle = try FileHandle(forWritingTo: demo.database)
    try handle.seek(toOffset: 4096 * 3)
    try handle.write(contentsOf: Data(repeating: 0xFF, count: 4096 * 4))
    try handle.close()
    #expect(throws: BackupError.damagedCopy) { try demo.read() }
    #expect(try contents(demo.temporary).isEmpty)
}

@Test func tellsALibraryWithoutICloudApart() throws {
    let demo = try Demo([DemoItem(fp("a"))])
    try FileManager.default.removeItem(at: demo.database)
    #expect(throws: BackupError.notInICloud) { try demo.read() }
}

@Test func findsWhichFilesAreOnThisMac() throws {
    let demo = try Demo([DemoItem(fp("a"))])
    #expect(throws: (any Error).self) { try LocalFiles.fingerprints(library: demo.library, temporary: demo.temporary) }
    try demo.createPhotosDatabase("""
        CREATE TABLE ZINTERNALRESOURCE (ZFINGERPRINT TEXT, ZLOCALAVAILABILITY INTEGER, ZDATASTORESUBTYPE INTEGER);
        INSERT INTO ZINTERNALRESOURCE VALUES ('\(fp("here"))', 1, 1), ('\(fp("edit"))', 1, 16), ('\(fp("cloud"))', -1, 1),
          ('\(fp("preview"))', 1, 5), (NULL, 1, 1);
        """)
    #expect(try LocalFiles.fingerprints(library: demo.library, temporary: demo.temporary) == [print(fp("here")), print(fp("edit"))])
    #expect(try contents(demo.temporary).isEmpty)
}
