import Foundation

extension PhotosLibrary {
    /// Reads every asset, including hidden, trashed and shared ones.
    public func loadAssets() throws -> [Asset] {
        try checkAccess()
        let database = try SQLiteDatabase(readOnly: databaseURL)
        // One transaction, so all queries see the same moment even while Photos is writing.
        try database.execute("BEGIN")
        defer { try? database.execute("COMMIT") }
        return try AssetLoader(library: self, database: database).load()
    }
}

/// Apple doesn't document this schema and renames parts of it between releases. Core Data also
/// numbers its join tables per release (`Z_33ASSETS`). So optional columns are looked up first and
/// read as NULL when missing, and join tables are found by pattern.
private struct AssetLoader {
    let library: PhotosLibrary
    let database: SQLiteDatabase
    let tables: [String]

    init(library: PhotosLibrary, database: SQLiteDatabase) throws {
        self.library = library
        self.database = database
        tables = try database.tableNames()
    }

    func load() throws -> [Asset] {
        guard tables.contains("ZASSET"), tables.contains("ZADDITIONALASSETATTRIBUTES") else {
            throw PhotosLibrary.OpenError.notALibrary
        }
        let albums = try albumsByAsset()
        let keywords = try keywordsByAttributes()
        let people = try peopleByAsset()

        let asset = try Columns("a", "ZASSET", database)
        let extra = try Columns("x", "ZADDITIONALASSETATTRIBUTES", database)
        let hasExif = tables.contains("ZEXTENDEDATTRIBUTES") && asset.has("ZEXTENDEDATTRIBUTES")
        let exif = hasExif ? try Columns("e", "ZEXTENDEDATTRIBUTES", database) : .none
        let hasCaption = tables.contains("ZASSETDESCRIPTION") && extra.has("ZASSETDESCRIPTION")
        let hasShare = tables.contains("ZSHARE") && asset.has("ZCOLLECTIONSHARE")

        // Keep in step with the indexes below.
        let columns = [
            "a.Z_PK", "x.Z_PK", "a.ZUUID", asset["ZDIRECTORY"], asset["ZFILENAME"],              // 0
            extra["ZORIGINALFILENAME"], asset["ZKIND"], asset["ZKINDSUBTYPE"],                    // 5
            asset["ZISDETECTEDSCREENSHOT"], asset["ZBUNDLESCOPE"],                                // 8
            extra["ZTITLE"], hasCaption ? "d.ZLONGDESCRIPTION" : "NULL",                          // 10
            asset["ZDATECREATED"], asset["ZADDEDDATE"], asset["ZMODIFICATIONDATE"],               // 12
            asset["ZTRASHEDDATE"], extra["ZTIMEZONEOFFSET"],                                      // 15
            asset["ZWIDTH"], asset["ZHEIGHT"], asset["ZDURATION"], extra["ZORIGINALFILESIZE"],    // 17
            asset["ZUNIFORMTYPEIDENTIFIER"], asset["ZFAVORITE"], asset["ZHIDDEN"],                // 21
            asset["ZTRASHEDSTATE"], asset["ZADJUSTMENTSSTATE"], asset["ZAVALANCHEUUID"],          // 24
            asset["ZLATITUDE"], asset["ZLONGITUDE"],                                              // 27
            exif["ZCAMERAMAKE"], exif["ZCAMERAMODEL"], exif["ZLENSMODEL"], exif["ZISO"],          // 29
            exif["ZAPERTURE"], exif["ZSHUTTERSPEED"], exif["ZFOCALLENGTH"],                       // 33
            exif["ZFOCALLENGTHIN35MM"], hasShare ? "s.ZTITLE" : "NULL",                           // 36
            asset["ZACTIVELIBRARYSCOPEPARTICIPATIONSTATE"],                                       // 38
            extra["ZORIGINALWIDTH"], extra["ZORIGINALHEIGHT"], extra["ZORIGINALORIENTATION"],     // 39
            asset["ZDEPTHTYPE"], asset["ZHDRTYPE"], asset["ZSPATIALTYPE"],                        // 42
            extra["ZCAMERACAPTUREDEVICE"],                                                        // 45
        ]
        var sql = "SELECT \(columns.joined(separator: ", ")) FROM ZASSET a"
        sql += " LEFT JOIN ZADDITIONALASSETATTRIBUTES x ON x.Z_PK = a.ZADDITIONALATTRIBUTES"
        if hasExif { sql += " LEFT JOIN ZEXTENDEDATTRIBUTES e ON e.Z_PK = a.ZEXTENDEDATTRIBUTES" }
        if hasCaption { sql += " LEFT JOIN ZASSETDESCRIPTION d ON d.Z_PK = x.ZASSETDESCRIPTION" }
        if hasShare { sql += " LEFT JOIN ZSHARE s ON s.Z_PK = a.ZCOLLECTIONSHARE" }

        // Plain strings: building a URL per asset dominates the load time on large libraries.
        let originals = Dictionary(uniqueKeysWithValues: Asset.Source.allCases.map {
            ($0, library.originalsFolder($0).path(percentEncoded: false))
        })
        var assets: [Asset] = []
        try database.query(sql) { row in
            guard let key = row.int(0), let id = row.string(2) else { return }
            let source = Asset.Source(bundleScope: row.int(9) ?? 0, isInSharedLibrary: row.bool(38))
            let storedName = row.string(4)

            var originalURL: URL?
            if let storedName {
                let path = "\(originals[source]!)/\(row.string(3) ?? "")/\(storedName)"
                if access(path, F_OK) == 0 { originalURL = URL(filePath: path, directoryHint: .notDirectory) }
            }

            // -180/-180 is Photos' marker for "no location".
            var coordinate: Asset.Coordinate?
            if let latitude = row.double(27), let longitude = row.double(28), latitude >= -90 {
                coordinate = .init(latitude: latitude, longitude: longitude)
            }

            var original: Asset.Original?
            if let width = row.int(39), let height = row.int(40), let orientation = row.int(41) {
                original = .init(width: width, height: height, orientation: orientation)
            }

            let kind = Asset.Kind(kind: row.int(6) ?? 0, subtype: row.int(7) ?? 0, isScreenshot: row.bool(8))
            let sharedAlbum = row.string(37).map { [$0] } ?? []
            assets.append(Asset(
                id: id,
                filename: row.string(5) ?? storedName ?? id,
                kind: kind,
                types: types(row, id: id, kind: kind, source: source),
                source: source,
                title: row.string(10),
                caption: row.string(11),
                dateTaken: row.date(12),
                dateAdded: row.date(13),
                dateModified: row.date(14),
                dateTrashed: row.date(15),
                timeZoneOffset: row.int(16),
                width: row.int(17) ?? 0,
                height: row.int(18) ?? 0,
                duration: row.double(19).flatMap { $0 > 0 ? $0 : nil },
                fileSize: row.int(20).flatMap { $0 > 0 ? $0 : nil },
                typeIdentifier: row.string(21),
                isFavorite: row.bool(22),
                isHidden: row.bool(23),
                isTrashed: row.bool(24),
                isEdited: row.bool(25),
                isEditedByCamera: row.int(25) == 3, // 2 is an edit someone made
                original: original,
                isBurst: row.string(26) != nil,
                coordinate: coordinate,
                camera: .init(
                    make: row.string(29), model: row.string(30), lens: row.string(31),
                    iso: row.int(32).flatMap { $0 > 0 ? $0 : nil },
                    aperture: row.double(33).flatMap { $0 > 0 ? $0 : nil },
                    shutterSpeed: row.double(34).flatMap { $0 > 0 ? $0 : nil },
                    focalLength: row.double(35).flatMap { $0 > 0 ? $0 : nil },
                    focalLength35mm: row.int(36).flatMap { $0 > 0 ? $0 : nil }),
                albums: (albums[key] ?? []) + sharedAlbum,
                keywords: row.int(1).flatMap { keywords[$0] } ?? [],
                people: people[key] ?? [],
                originalURL: originalURL))
        }
        return assets
    }

    private func types(_ row: SQLiteDatabase.Row, id: Asset.ID, kind: Asset.Kind, source: Asset.Source) -> [Asset.MediaType] {
        var types: Set<Asset.MediaType> = []
        if let type = Asset.MediaType(kind) { types.insert(type) }
        // The front camera.
        if row.int(45) == 1 { types.insert(.selfie) }
        if row.string(26) != nil { types.insert(.burst) }
        if row.bool(44) { types.insert(.spatial) }
        // 2 and 3 are photos merged from several exposures, 5 is video, 10 and 11 are HDR photos.
        // 4 is the plain exposure kept beside a merged one.
        if let hdr = row.int(43), [2, 3, 5, 10, 11].contains(hdr) { types.insert(.hdr) }
        if let identifier = row.string(21) {
            if identifier == "com.compuserve.gif" { types.insert(.animated) }
            if identifier.hasSuffix("raw-image") { types.insert(.raw) }
        }

        let hasDepth = row.bool(42)
        if kind.isVideo {
            if hasDepth { types.insert(.cinematic) }
        } else if hasDepth || kind == .livePhoto {
            // Whether an effect is on is only in the edits file. Few assets have one, so this stays quick.
            let isEdited = row.bool(25)
            let edits = isEdited ? Edits.namesInUse(at: library.editsURL(id: id, source: source)) : nil
            if hasDepth {
                let isPortrait = edits?.contains("Portrait") ?? (row.int(25) == 3)
                types.insert(isPortrait ? .portrait : .depth)
            }
            for effect in [Asset.MediaType.loop, .bounce, .longExposure]
            where edits?.contains(effect.rawValue) == true { types.insert(effect) }
        }
        return Asset.MediaType.allCases.filter(types.contains)
    }

    // MARK: - To-many relationships

    private func albumsByAsset() throws -> [Int: [String]] {
        for table in tables where table.wholeMatch(of: /Z_\d+ASSETS/) != nil {
            let columns = try database.columnNames(of: table)
            guard let album = columns.first(where: { $0.wholeMatch(of: /Z_\d+ALBUMS/) != nil }),
                  let asset = columns.first(where: { $0.wholeMatch(of: /Z_\d+ASSETS/) != nil })
            else { continue }
            // 2 is an album the user made, 1505 a shared album. Others are internal, such as imports.
            return try group("""
                SELECT j.\(asset), g.ZTITLE FROM \(table) j JOIN ZGENERICALBUM g ON g.Z_PK = j.\(album)
                WHERE g.ZKIND IN (2, 1505) AND IFNULL(g.ZTRASHEDSTATE, 0) = 0
                """)
        }
        return [:]
    }

    private func keywordsByAttributes() throws -> [Int: [String]] {
        for table in tables where table.wholeMatch(of: /Z_\d+KEYWORDS/) != nil {
            let columns = try database.columnNames(of: table)
            guard let attributes = columns.first(where: { $0.wholeMatch(of: /Z_\d+ASSETATTRIBUTES/) != nil }),
                  let keyword = columns.first(where: { $0.wholeMatch(of: /Z_\d+KEYWORDS/) != nil })
            else { continue }
            return try group("""
                SELECT j.\(attributes), k.ZTITLE FROM \(table) j JOIN ZKEYWORD k ON k.Z_PK = j.\(keyword)
                """)
        }
        return [:]
    }

    private func peopleByAsset() throws -> [Int: [String]] {
        guard tables.contains("ZDETECTEDFACE"), tables.contains("ZPERSON") else { return [:] }
        let columns = try database.columnNames(of: "ZDETECTEDFACE")
        // Older releases named these ZASSET and ZPERSON.
        guard let asset = ["ZASSETFORFACE", "ZASSET"].first(where: columns.contains),
              let person = ["ZPERSONFORFACE", "ZPERSON"].first(where: columns.contains)
        else { return [:] }
        return try group("""
            SELECT f.\(asset), p.ZFULLNAME FROM ZDETECTEDFACE f JOIN ZPERSON p ON p.Z_PK = f.\(person)
            WHERE p.ZFULLNAME <> ''
            """)
    }

    /// Collects (key, name) rows into sorted names without duplicates.
    private func group(_ sql: String) throws -> [Int: [String]] {
        var sets: [Int: Set<String>] = [:]
        try database.query(sql) { row in
            if let key = row.int(0), let name = row.string(1) { sets[key, default: []].insert(name) }
        }
        return sets.mapValues { $0.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    }
}

/// SQL for a table's columns, or `NULL` for ones this version of the schema lacks.
private struct Columns {
    let alias: String
    let names: Set<String>

    static let none = Columns(alias: "", names: [])

    private init(alias: String, names: Set<String>) {
        self.alias = alias
        self.names = names
    }

    init(_ alias: String, _ table: String, _ database: SQLiteDatabase) throws {
        self.init(alias: alias, names: try database.columnNames(of: table))
    }

    func has(_ name: String) -> Bool { names.contains(name) }
    subscript(name: String) -> String { has(name) ? "\(alias).\(name)" : "NULL" }
}
