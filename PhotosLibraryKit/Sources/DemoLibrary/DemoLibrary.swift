import CoreGraphics
import Foundation
import ImageIO
import SQLite3
import UniformTypeIdentifiers

/// Writes a synthetic `.photoslibrary` with the parts of the schema PhotosLibraryKit reads.
public enum DemoLibrary {
    public struct DemoAsset {
        public var uuid = UUID().uuidString
        public var filename = "IMG_0001.HEIC"
        public var kind = 0
        public var subtype = 0
        public var scope = 0
        public var type = "public.heic"
        public var taken: Double? = 0
        public var timeZoneOffset: Int?
        public var width = 4032
        public var height = 3024
        public var duration = 0.0
        public var size: Int? = 1_000_000
        public var favorite = false
        public var hidden = false
        public var trashed = false
        public var burst = false
        /// Photos' own codes: depth 1 is a photo with depth, 2 a Cinematic video.
        public var depthType = 0
        public var hdrType = 0
        public var spatialType = 0
        public var frontCamera = false
        public var edited = false
        public var editedByCamera = false
        /// The JSON Photos would save for the edits. Without it, an edited asset has no details.
        public var edits: String?
        public var editFormat = "com.apple.photo"
        public var editor = "com.apple.mobileslideshow"
        public var originalOrientation = 1
        /// Defaults to the asset's own size.
        public var originalSize: (width: Int, height: Int)?
        public var latitude = -180.0
        public var longitude = -180.0
        public var title: String?
        public var caption: String?
        public var make: String?
        public var model: String?
        public var albums: [String] = []
        public var sharedAlbum: String?
        public var inSharedLibrary = false
        public var keywords: [String] = []
        public var people: [String] = []
        public var hasOriginal = true

        public init() {}
    }

    struct Failure: Error { let message: String }

    public static func create(at url: URL, assets: [DemoAsset], withImages: Bool = false) throws {
        let files = FileManager.default
        try files.createDirectory(at: url.appending(path: "database"), withIntermediateDirectories: true)
        var db: OpaquePointer?
        guard sqlite3_open(url.appending(path: "database/Photos.sqlite").path(percentEncoded: false), &db) == SQLITE_OK
        else { throw Failure(message: "open") }
        defer { sqlite3_close(db) }

        func run(_ sql: String) throws {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
                throw Failure(message: String(cString: sqlite3_errmsg(db)) + " in " + sql)
            }
        }
        func text(_ value: String?) -> String {
            value.map { "'" + $0.replacingOccurrences(of: "'", with: "''") + "'" } ?? "NULL"
        }
        func number<T: Numeric>(_ value: T?) -> String { value.map { "\($0)" } ?? "NULL" }
        func flag(_ value: Bool) -> Int { value ? 1 : 0 }

        try run("PRAGMA journal_mode = WAL")
        try run("BEGIN")
        try run(schema)

        var names: [String: [String: Int]] = [:]
        func key(_ table: String, _ name: String, insert: (Int) -> String) throws -> Int {
            if let key = names[table]?[name] { return key }
            let key = (names[table]?.count ?? 0) + 1
            names[table, default: [:]][name] = key
            try run(insert(key))
            return key
        }

        for (index, asset) in assets.enumerated() {
            let pk = index + 1
            let attributes = pk + 100_000 // deliberately different from the asset's key
            let shard = String(asset.uuid.prefix(1))
            let directory = asset.scope == 2 ? "1/\(asset.uuid)" : shard
            let stored = asset.uuid + "." + (asset.filename as NSString).pathExtension.lowercased()
            var share: Int?
            if let title = asset.sharedAlbum {
                share = try key("ZSHARE", title) { "INSERT INTO ZSHARE VALUES (\($0), \(text(title)))" }
            }
            try run("""
                INSERT INTO ZASSET VALUES (\(pk), \(attributes), \(pk), \(number(share)), \(text(asset.uuid)),
                \(text(directory)), \(text(stored)), \(asset.kind), \(asset.subtype), \(asset.scope),
                \(number(asset.taken)), \(number(asset.taken.map { $0 + 3600 })), \(number(asset.taken.map { $0 + 7200 })),
                \(asset.trashed ? number(asset.taken.map { $0 + 86400 }) : "NULL"),
                \(asset.width), \(asset.height), \(asset.duration), \(text(asset.type)), \(flag(asset.favorite)),
                \(flag(asset.hidden)), \(flag(asset.trashed)), \(asset.editedByCamera ? 3 : asset.edited ? 2 : 0), \(asset.burst ? "'burst'" : "NULL"),
                \(asset.latitude), \(asset.longitude), \(flag(asset.inSharedLibrary)),
                \(asset.depthType), \(asset.hdrType), \(asset.spatialType))
                """)
            try run("""
                INSERT INTO ZADDITIONALASSETATTRIBUTES VALUES (\(attributes), \(asset.caption == nil ? "NULL" : "\(pk)"),
                \(text(asset.filename)), \(text(asset.title)), \(number(asset.timeZoneOffset)), \(number(asset.size)),
                \(asset.originalSize?.width ?? asset.width), \(asset.originalSize?.height ?? asset.height),
                \(asset.originalOrientation), \(flag(asset.frontCamera)))
                """)
            if let caption = asset.caption {
                try run("INSERT INTO ZASSETDESCRIPTION VALUES (\(pk), \(text(caption)))")
            }
            try run("""
                INSERT INTO ZEXTENDEDATTRIBUTES VALUES (\(pk), \(text(asset.make)), \(text(asset.model)), NULL,
                \(asset.make == nil ? "NULL, NULL, NULL, NULL, NULL" : "100, 1.8, 0.008, 5.7, 26"))
                """)
            for album in asset.albums {
                let id = try key("ZGENERICALBUM", album) { "INSERT INTO ZGENERICALBUM VALUES (\($0), 2, 0, \(text(album)))" }
                try run("INSERT INTO Z_33ASSETS VALUES (\(id), \(pk))")
            }
            for keyword in asset.keywords {
                let id = try key("ZKEYWORD", keyword) { "INSERT INTO ZKEYWORD VALUES (\($0), \(text(keyword)))" }
                try run("INSERT INTO Z_1KEYWORDS VALUES (\(attributes), \(id))")
            }
            for person in asset.people {
                let id = try key("ZPERSON", person) { "INSERT INTO ZPERSON VALUES (\($0), \(text(person)))" }
                try run("INSERT INTO ZDETECTEDFACE (ZASSETFORFACE, ZPERSONFORFACE) VALUES (\(pk), \(id))")
            }

            let scope = [2: "scopes/cloudsharing/", 3: "scopes/syndication/"][asset.scope] ?? ""
            if asset.hasOriginal {
                let folder = url.appending(path: scope + (asset.scope == 2 ? "data/" : "originals/") + directory)
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
                let original = folder.appending(path: stored)
                if withImages && asset.kind == 0 {
                    try writeImage(index, CGSize(width: asset.width / 2, height: asset.height / 2), to: original)
                } else {
                    try Data().write(to: original)
                }
            }
            if let edits = asset.edits {
                let file: [String: Any] = [
                    "adjustmentFormatIdentifier": asset.editFormat,
                    "adjustmentFormatVersion": "1.0",
                    "adjustmentEditorBundleID": asset.editor,
                    "adjustmentTimestamp": Date(timeIntervalSinceReferenceDate: (asset.taken ?? 0) + 7200),
                    "adjustmentData": try (Data(edits.utf8) as NSData).compressed(using: .zlib) as Data,
                ]
                let folder = url.appending(path: scope + "resources/renders/\(shard)")
                try files.createDirectory(at: folder, withIntermediateDirectories: true)
                try PropertyListSerialization.data(fromPropertyList: file, format: .binary, options: 0)
                    .write(to: folder.appending(path: asset.uuid + ".plist"))
            }
            if withImages {
                let derivatives = url.appending(path: scope + "resources/derivatives")
                let landscape = asset.width >= asset.height
                try writeImage(index, landscape ? CGSize(width: 1024, height: 768) : CGSize(width: 768, height: 1024),
                               to: derivatives.appending(path: "\(shard)/\(asset.uuid)_1_105_c.jpeg"))
                try writeImage(index, landscape ? CGSize(width: 240, height: 180) : CGSize(width: 180, height: 240),
                               to: derivatives.appending(path: "masters/\(shard)/\(asset.uuid)_4_5005_c.jpeg"))
            }
        }
        try run("COMMIT")
    }

    public static func sampleAssets(count: Int) -> [DemoAsset] {
        let albums = ["Lisbon 2024", "Garden", "Best of", "Hiking"]
        let people = ["Ada Example", "Ben Example", "Cleo Example"]
        return (0..<count).map { i in
            var asset = DemoAsset()
            asset.filename = "IMG_\(i + 1).HEIC"
            asset.taken = 700_000_000 + Double(i) * 86_400 * 1.37
            asset.size = 900_000 + (i * 7_919_113) % 9_000_000
            asset.favorite = i % 9 == 0
            asset.edited = i % 7 == 0
            asset.hasOriginal = i % 3 != 0
            asset.make = "Apple"
            asset.model = i % 2 == 0 ? "iPhone 15 Pro" : "iPhone 12 mini"
            if i % 4 == 1 { swap(&asset.width, &asset.height) }
            if i % 2 == 0 { asset.albums.append(albums[i / 2 % albums.count]) }
            if i % 6 == 0 { asset.albums.append("Favorites to print") }
            if i % 5 == 0 { asset.keywords = ["travel", "print"] }
            if i % 3 == 0 { asset.people = [people[i / 3 % people.count]] }
            if i % 4 == 0 { (asset.latitude, asset.longitude, asset.timeZoneOffset) = (38.7139, -9.1394, 3600) }
            if i % 10 == 0 { (asset.title, asset.caption) = ("Sample \(i)", "A generated picture, number \(i).") }
            switch i % 11 {
            case 3:
                (asset.kind, asset.filename, asset.type) = (1, "IMG_\(i + 1).MOV", "com.apple.quicktime-movie")
                (asset.duration, asset.size) = (Double(7 + i * 13 % 600), 20_000_000 + i * 1_000_003)
                (asset.width, asset.height) = (3840, 2160)
            case 5: asset.subtype = 2
            case 7:
                (asset.subtype, asset.filename, asset.type) = (10, "IMG_\(i + 1).PNG", "public.png")
                (asset.width, asset.height, asset.make, asset.model) = (1179, 2556, nil, nil)
            default: break
            }
            asset.hdrType = i % 2 == 0 ? (asset.kind == 1 ? 5 : 10) : 0
            asset.frontCamera = i % 8 == 1
            asset.depthType = asset.kind == 1 ? (i % 4 == 1 ? 2 : 0) : (i % 7 == 0 || i % 5 == 2 ? 1 : 0)
            if asset.edited { asset.edits = sampleEdits[i / 7 % sampleEdits.count] }
            switch i % 17 {
            case 4: (asset.scope, asset.sharedAlbum, asset.albums) = (2, "Family", [])
            case 8: (asset.scope, asset.albums) = (3, [])
            case 12: asset.trashed = true
            case 15: asset.hidden = true
            default: asset.inSharedLibrary = i % 2 == 0
            }
            return asset
        }
    }

    private static let sampleEdits = [
        #"""
        {"metadata": {"orientation": 6}, "adjustments": [
          {"identifier": "SmartTone", "enabled": true, "settings": {"auto": true, "inputLight": 0.3, "offsetExposure": 0.4, "offsetShadows": 0.2}},
          {"identifier": "SmartColor", "enabled": false, "settings": {"offsetSaturation": 0.5}},
          {"identifier": "Crop", "enabled": true, "settings": {"straightenAngle": -1.52, "pitch": 0, "yaw": 0}},
          {"identifier": "Effect", "enabled": true, "settings": {"effectName": "3DVividWarm", "effectIntensity": 0.8}}]}
        """#,
        #"""
        {"metadata": {"orientation": 1}, "adjustments": [
          {"identifier": "DepthEffect", "enabled": true, "settings": {"aperture": 4.5}}]}
        """#,
        #"{"metadata": {"orientation": 1}, "adjustments": []}"#,
        nil,
    ]

    private static func writeImage(_ seed: Int, _ size: CGSize, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let hue = CGFloat(seed * 37 % 100) / 100
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure(message: "image") }
        context.setFillColor(red: hue, green: 0.55, blue: 1 - hue, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.setFillColor(red: 1, green: 0.95, blue: 0.7, alpha: 1)
        let sun = size.width * 0.25
        context.fillEllipse(in: CGRect(x: size.width * hue * 0.7, y: size.height * 0.55, width: sun, height: sun))
        context.setFillColor(red: 0.12, green: 0.3 + hue * 0.3, blue: 0.25, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height * 0.3))
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure(message: "image") }
    }

    private static let schema = """
        CREATE TABLE ZASSET (Z_PK INTEGER PRIMARY KEY, ZADDITIONALATTRIBUTES INTEGER, ZEXTENDEDATTRIBUTES INTEGER,
          ZCOLLECTIONSHARE INTEGER, ZUUID TEXT, ZDIRECTORY TEXT, ZFILENAME TEXT, ZKIND INTEGER, ZKINDSUBTYPE INTEGER,
          ZBUNDLESCOPE INTEGER, ZDATECREATED REAL, ZADDEDDATE REAL, ZMODIFICATIONDATE REAL, ZTRASHEDDATE REAL,
          ZWIDTH INTEGER, ZHEIGHT INTEGER, ZDURATION REAL, ZUNIFORMTYPEIDENTIFIER TEXT, ZFAVORITE INTEGER,
          ZHIDDEN INTEGER, ZTRASHEDSTATE INTEGER, ZADJUSTMENTSSTATE INTEGER, ZAVALANCHEUUID TEXT,
          ZLATITUDE REAL, ZLONGITUDE REAL, ZACTIVELIBRARYSCOPEPARTICIPATIONSTATE INTEGER,
          ZDEPTHTYPE INTEGER, ZHDRTYPE INTEGER, ZSPATIALTYPE INTEGER);
        CREATE TABLE ZADDITIONALASSETATTRIBUTES (Z_PK INTEGER PRIMARY KEY, ZASSETDESCRIPTION INTEGER,
          ZORIGINALFILENAME TEXT, ZTITLE TEXT, ZTIMEZONEOFFSET INTEGER, ZORIGINALFILESIZE INTEGER,
          ZORIGINALWIDTH INTEGER, ZORIGINALHEIGHT INTEGER, ZORIGINALORIENTATION INTEGER,
          ZCAMERACAPTUREDEVICE INTEGER);
        CREATE TABLE ZASSETDESCRIPTION (Z_PK INTEGER PRIMARY KEY, ZLONGDESCRIPTION TEXT);
        CREATE TABLE ZEXTENDEDATTRIBUTES (Z_PK INTEGER PRIMARY KEY, ZCAMERAMAKE TEXT, ZCAMERAMODEL TEXT,
          ZLENSMODEL TEXT, ZISO INTEGER, ZAPERTURE REAL, ZSHUTTERSPEED REAL, ZFOCALLENGTH REAL,
          ZFOCALLENGTHIN35MM INTEGER);
        CREATE TABLE ZGENERICALBUM (Z_PK INTEGER PRIMARY KEY, ZKIND INTEGER, ZTRASHEDSTATE INTEGER, ZTITLE TEXT);
        CREATE TABLE Z_33ASSETS (Z_33ALBUMS INTEGER, Z_3ASSETS INTEGER);
        CREATE TABLE ZSHARE (Z_PK INTEGER PRIMARY KEY, ZTITLE TEXT);
        CREATE TABLE ZKEYWORD (Z_PK INTEGER PRIMARY KEY, ZTITLE TEXT);
        CREATE TABLE Z_1KEYWORDS (Z_1ASSETATTRIBUTES INTEGER, Z_52KEYWORDS INTEGER);
        CREATE TABLE ZPERSON (Z_PK INTEGER PRIMARY KEY, ZFULLNAME TEXT);
        CREATE TABLE ZDETECTEDFACE (Z_PK INTEGER PRIMARY KEY, ZASSETFORFACE INTEGER, ZPERSONFORFACE INTEGER);
        """
}
