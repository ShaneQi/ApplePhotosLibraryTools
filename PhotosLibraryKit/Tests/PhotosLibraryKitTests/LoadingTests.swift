import DemoLibrary
import Foundation
import SQLite3
import Testing
@testable import PhotosLibraryKit

private func withLibrary(
    _ assets: [DemoLibrary.DemoAsset], _ body: (PhotosLibrary) throws -> Void
) throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).photoslibrary")
    defer { try? FileManager.default.removeItem(at: url) }
    try DemoLibrary.create(at: url, assets: assets)
    try body(PhotosLibrary(url: url))
}

private func demo(_ change: (inout DemoLibrary.DemoAsset) -> Void) -> DemoLibrary.DemoAsset {
    var asset = DemoLibrary.DemoAsset()
    change(&asset)
    return asset
}

@Test func readsMetadataAndRelationships() throws {
    let input = demo {
        $0.filename = "It's.HEIC"
        $0.taken = 12_345
        $0.title = "Title"
        $0.caption = "Caption"
        $0.make = "Apple"
        $0.model = "iPhone 15"
        $0.albums = ["B", "A"]
        $0.keywords = ["k"]
        $0.people = ["Ada", "Ada"]
        $0.latitude = 1.5
        $0.longitude = -2.5
    }
    // The first asset makes keys differ between tables.
    try withLibrary([demo { $0.keywords = ["other"] }, input]) { library in
        let asset = try #require(try library.loadAssets().first { $0.id == input.uuid })
        #expect(asset.filename == "It's.HEIC")
        #expect(asset.dateTaken == Date(timeIntervalSinceReferenceDate: 12_345))
        #expect(asset.title == "Title")
        #expect(asset.caption == "Caption")
        #expect(asset.camera.name == "Apple iPhone 15")
        #expect(asset.albums == ["A", "B"])
        #expect(asset.keywords == ["k"])
        #expect(asset.people == ["Ada"])
        #expect(asset.coordinate == .init(latitude: 1.5, longitude: -2.5))
        #expect(asset.originalURL != nil)
    }
}

@Test func listsHiddenTrashedAndSharedAssets() throws {
    try withLibrary([
        demo { $0.hidden = true },
        demo { $0.trashed = true },
        demo { $0.scope = 2; $0.sharedAlbum = "Family" },
        demo { $0.scope = 3 },
    ]) { library in
        let assets = try library.loadAssets()
        #expect(assets.count == 4)
        #expect(assets.contains { $0.isHidden })
        #expect(assets.contains { $0.isTrashed && $0.dateTrashed != nil })
        let shared = try #require(assets.first { $0.source == .sharedAlbum })
        #expect(shared.albums == ["Family"])
        #expect(shared.originalURL != nil)
        #expect(assets.contains { $0.source == .sharedWithYou && $0.originalURL != nil })
    }
}

@Test func tellsSharedLibraryFromPersonal() throws {
    let shared = demo { $0.inSharedLibrary = true }
    let personal = demo { _ in }
    try withLibrary([shared, personal]) { library in
        let assets = try library.loadAssets()
        #expect(assets.first { $0.id == shared.uuid }?.source == .sharedLibrary)
        #expect(assets.first { $0.id == personal.uuid }?.source == .personalLibrary)
        #expect(assets.allSatisfy { $0.originalURL != nil })
    }
}

@Test func treatsPlaceholdersAsMissing() throws {
    try withLibrary([demo { $0.size = 0; $0.hasOriginal = false }]) { library in
        let asset = try #require(try library.loadAssets().first)
        #expect(asset.coordinate == nil)
        #expect(asset.fileSize == nil)
        #expect(asset.duration == nil)
        #expect(asset.originalURL == nil)
    }
}

@Test func toleratesMissingTablesAndColumns() throws {
    try withLibrary([demo { $0.make = "Apple"; $0.keywords = ["k"] }]) { library in
        var db: OpaquePointer?
        sqlite3_open(library.databaseURL.path(percentEncoded: false), &db)
        for sql in ["DROP TABLE ZEXTENDEDATTRIBUTES", "DROP TABLE Z_1KEYWORDS", "DROP TABLE ZSHARE",
                    "ALTER TABLE ZASSET DROP COLUMN ZDURATION", "ALTER TABLE ZASSET DROP COLUMN ZDEPTHTYPE",
                    "ALTER TABLE ZASSET DROP COLUMN ZACTIVELIBRARYSCOPEPARTICIPATIONSTATE",
                    "ALTER TABLE ZDETECTEDFACE RENAME COLUMN ZASSETFORFACE TO ZASSET"] {
            #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }
        sqlite3_close(db)
        let assets = try library.loadAssets()
        #expect(assets.count == 1)
        #expect(assets.first?.camera.name == nil)
    }
}

@Test func reportsNonLibraries() throws {
    let library = PhotosLibrary(url: URL(filePath: "/nonexistent.photoslibrary"))
    #expect(throws: PhotosLibrary.OpenError.notALibrary) { try library.loadAssets() }
}

@Test func reportsDeniedAccess() throws {
    try withLibrary([demo { _ in }]) { library in
        let folder = library.url.appending(path: "database").path(percentEncoded: false)
        chmod(folder, 0)
        defer { chmod(folder, 0o755) }
        #expect(throws: PhotosLibrary.OpenError.accessDenied) { try library.loadAssets() }
    }
}

@Test func sortsNaturallyWithMissingValuesLast() throws {
    try withLibrary([
        demo { $0.filename = "IMG_10.HEIC"; $0.size = 5 },
        demo { $0.filename = "IMG_9.HEIC"; $0.size = nil },
        demo { $0.filename = "img_2.HEIC"; $0.size = 7 },
    ]) { library in
        let assets = try library.loadAssets()
        #expect(assets.sorted(ascending: true) { .text($0.filename) }.map(\.filename)
            == ["img_2.HEIC", "IMG_9.HEIC", "IMG_10.HEIC"])
        let size: (Asset) -> SortKey = { .number($0.fileSize.map(Double.init)) }
        #expect(assets.sorted(ascending: true, by: size).map(\.fileSize) == [5, 7, nil])
        #expect(assets.sorted(ascending: false, by: size).map(\.fileSize) == [7, 5, nil])
    }
}

@Test func fullFileIsTheEditedOneOrTheOriginalButNeverAPreview() throws {
    func name(_ files: [String], _ change: (inout DemoLibrary.DemoAsset) -> Void) throws -> String? {
        let asset = demo(change)
        var result: String?
        try withLibrary([asset]) { library in
            for file in files {
                let url = library.url.appending(path: "resources/\(file.contains("_1_105") ? "derivatives" : "renders")")
                    .appending(path: asset.uuid.prefix(1)).appending(path: asset.uuid + file)
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: url)
            }
            let loaded = try #require(try library.loadAssets().first)
            result = library.fullURL(for: loaded)?.lastPathComponent.replacingOccurrences(of: asset.uuid, with: "")
        }
        return result
    }
    let preview = "_1_105_c.jpeg"
    #expect(try name([preview]) { _ in } == ".heic")
    #expect(try name([preview]) { $0.hasOriginal = false } == nil)
    #expect(try name([]) { $0.hasOriginal = false } == nil)
    #expect(try name([preview, "_1_201_a.jpeg"]) { $0.edited = true } == "_1_201_a.jpeg")
    #expect(try name([preview]) { $0.edited = true } == nil)
    #expect(try name(["_2_0_a.mov"]) { ($0.edited, $0.kind, $0.filename) = (true, 1, "a.MOV") } == "_2_0_a.mov")
    #expect(try name([preview]) { ($0.edited, $0.kind, $0.filename) = (true, 1, "a.MOV") } == ".mov")
}

@Test func copiesFilesUnderTheirNamesWithoutReplacingAny() throws {
    try withLibrary([demo { $0.filename = "a.HEIC" }, demo { $0.filename = "a.HEIC" }, demo { $0.hasOriginal = false }]) { library in
        let folder = library.url.appending(path: "copies")
        let assets = try library.loadAssets()
        let names = { (urls: [URL]) in Set(urls.map(\.lastPathComponent)) }
        #expect(names(try library.copyFiles(of: assets, to: folder)) == ["a.HEIC", "a 2.HEIC"])
        #expect(names(try library.copyFiles(of: assets, to: folder)) == ["a 3.HEIC", "a 4.HEIC"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 4)
        let asset = try #require(assets.first)
        #expect(asset.photosAppURL.absoluteString == "photos://asset?identifier=\(asset.id)/L0/001")
    }
}

@Test func movesFilesOfOneItemUnderTheSameNumber() throws {
    try withLibrary([demo { $0.filename = "a.HEIC" }]) { library in
        let asset = try #require(try library.loadAssets().first)
        let folder = library.url.appending(path: "saved")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Only the second name is taken, so the first file has to move back and get a number too.
        try Data("old".utf8).write(to: folder.appending(path: "a.mov"))
        let files = ["x.heic", "y.mov"].map { library.url.appending(path: $0) }
        for file in files { try Data(file.lastPathComponent.utf8).write(to: file) }
        let saved = try PhotosLibrary.move(files, to: folder, naming: asset)
        #expect(saved.map(\.lastPathComponent) == ["a 2.HEIC", "a 2.mov"])
        #expect(try saved.map { try String(contentsOf: $0, encoding: .utf8) } == ["x.heic", "y.mov"])
        #expect(try String(contentsOf: folder.appending(path: "a.mov"), encoding: .utf8) == "old")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 3)
    }
}

@Test func filesOfTheSameTypeGetDifferentNames() throws {
    try withLibrary([demo { $0.filename = "a.JPG" }]) { library in
        let asset = try #require(try library.loadAssets().first)
        let files = ["x.jpg", "y.jpg"].map { library.url.appending(path: $0) }
        for file in files { try Data().write(to: file) }
        let saved = try PhotosLibrary.move(files, to: library.url, naming: asset)
        #expect(saved.map(\.lastPathComponent) == ["a.JPG", "a-2.JPG"])
    }
}

@Test func originalOfALivePhotoNeedsItsVideo() throws {
    try withLibrary([demo { $0.subtype = 2 }]) { library in
        let asset = try #require(try library.loadAssets().first)
        let photo = try #require(asset.originalURL)
        #expect(library.originalURLs(for: asset) == nil)
        let video = photo.deletingLastPathComponent().appending(path: asset.id + "_3.mov")
        try Data().write(to: video)
        #expect(library.originalURLs(for: asset) == [photo, video])
    }
}

@Test func originalIsNeverTheEditedFile() throws {
    try withLibrary([demo { $0.edited = true }, demo { $0.hasOriginal = false }]) { library in
        for asset in try library.loadAssets() {
            #expect(library.originalURLs(for: asset) == asset.originalURL.map { [$0] })
        }
    }
}

@Test func editedFileIsNeverTheOriginal() throws {
    try withLibrary([demo { ($0.edited, $0.kind, $0.filename) = (true, 1, "a.MOV") }]) { library in
        let asset = try #require(try library.loadAssets().first)
        #expect(library.fullURL(for: asset) == asset.originalURL)
        #expect(library.editedURL(for: asset) == nil)
    }
}

@Test func previewIsTheLargestOneHere() throws {
    try withLibrary([demo { $0.hasOriginal = false }]) { library in
        let asset = try #require(try library.loadAssets().first)
        #expect(library.fullURL(for: asset) == nil)
        for url in library.previewURLs(for: asset).reversed() {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
            #expect(library.previewURL(for: asset) == url)
        }
    }
}

@Test func noticesWhenAnOriginalComesAndGoes() throws {
    try withLibrary([demo { _ in }]) { library in
        let asset = try #require(try library.loadAssets().first)
        let url = try #require(asset.originalURL)
        #expect(asset.recheckingOriginal() == nil)
        let aside = library.url.appending(path: "aside")
        try FileManager.default.moveItem(at: url, to: aside)
        let missing = try #require(asset.recheckingOriginal())
        #expect(missing.originalURL == nil)
        #expect(library.fullURL(for: missing) == nil)
        try FileManager.default.moveItem(at: aside, to: url)
        // Files are looked up as they are now, not as they were when last checked.
        #expect(library.fullURL(for: missing) == url)
        let back = try #require(missing.recheckingOriginal())
        #expect(back.originalURL == url)
        // Nothing else may change on the way.
        func fields(_ asset: Asset) -> [String] { Mirror(reflecting: asset).children.map { "\($0.label ?? ""): \($0.value)" } }
        #expect(fields(back) == fields(asset))
    }
}

@Test func listsEveryTypeThatApplies() throws {
    func types(_ change: (inout DemoLibrary.DemoAsset) -> Void) throws -> [Asset.MediaType] {
        var result: [Asset.MediaType] = []
        try withLibrary([demo(change)]) { result = try #require(try $0.loadAssets().first).types }
        return result
    }
    func edits(_ identifier: String, on: Bool = true, _ settings: String = "") -> String {
        #"{"adjustments": [{"identifier": "\#(identifier)", "enabled": \#(on), "settings": {\#(settings)}}]}"#
    }
    #expect(try types { _ in } == [])
    #expect(try types { ($0.subtype, $0.frontCamera, $0.burst, $0.hdrType) = (2, true, true, 10) }
        == [.livePhoto, .selfie, .burst, .hdr])
    #expect(try types { $0.hdrType = 4 } == [])
    #expect(try types { ($0.kind, $0.depthType, $0.hdrType) = (1, 2, 5) } == [.cinematic, .hdr])
    #expect(try types { ($0.kind, $0.spatialType) = (1, 1) } == [.spatial])
    #expect(try types { $0.type = "com.compuserve.gif" } == [.animated])
    #expect(try types { $0.type = "com.adobe.raw-image" } == [.raw])
    // Depth alone isn't a Portrait: the effect has to be on.
    #expect(try types { $0.depthType = 1 } == [.depth])
    #expect(try types { ($0.depthType, $0.editedByCamera, $0.edits) = (1, true, edits("DepthEffect")) } == [.portrait])
    #expect(try types { ($0.depthType, $0.edited, $0.edits) = (1, true, edits("DepthEffect", on: false)) } == [.depth])
    #expect(try types { ($0.depthType, $0.editedByCamera) = (1, true) } == [.portrait])
    #expect(try types { ($0.subtype, $0.edited, $0.edits) = (2, true, edits("AutoLoop", #""flavor": "Mirror""#)) }
        == [.livePhoto, .bounce])
}

@Test func findsItemsByType() throws {
    try withLibrary([demo { $0.depthType = 1; $0.editedByCamera = true }, demo { _ in }]) { library in
        let assets = try library.loadAssets()
        #expect(assets.map { $0.matches("portrait") } == [true, false])
    }
}

/// Opt-in check against a real library. Prints counts and timings only:
/// `PHOTOS_LIBRARY="$HOME/Pictures/Photos Library.photoslibrary" swift test -c release --filter realLibrary`
@Test(.enabled(if: ProcessInfo.processInfo.environment["PHOTOS_LIBRARY"] != nil))
func realLibrary() throws {
    let library = PhotosLibrary(url: URL(filePath: ProcessInfo.processInfo.environment["PHOTOS_LIBRARY"]!))
    let clock = ContinuousClock()
    var assets: [Asset] = []
    let load = try clock.measure { assets = try library.loadAssets() }
    let sort = clock.measure { _ = assets.sorted(ascending: true) { .text($0.filename) } }
    let thumbnails = assets.filter {
        FileManager.default.fileExists(atPath: library.thumbnailURL(for: $0).path(percentEncoded: false))
    }.count
    print("""
        assets \(assets.count), load \(load), sort by name \(sort), thumbnails \(thumbnails), \
        originals here \(assets.count { $0.originalURL != nil }), in albums \(assets.count { !$0.albums.isEmpty }), \
        with people \(assets.count { !$0.people.isEmpty }), with keywords \(assets.count { !$0.keywords.isEmpty }), \
        with camera \(assets.count { $0.camera.name != nil }), with location \(assets.count { $0.coordinate != nil })
        """)
    for source in Asset.Source.allCases { print(source.rawValue, assets.count { $0.source == source }) }
    for type in Asset.MediaType.allCases { print(type.rawValue, assets.count { $0.types.contains(type) && $0.source.isLibrary && !$0.isTrashed }) }
    #expect(!assets.isEmpty)
    #expect(Set(assets.map(\.id)).count == assets.count)
}
