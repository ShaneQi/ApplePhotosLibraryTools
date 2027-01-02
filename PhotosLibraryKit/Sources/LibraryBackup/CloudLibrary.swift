import Foundation
import PhotosLibraryKit

/// What a file in the backup is.
public enum FileKind: String, CaseIterable, Sendable {
    case original, livePhotoVideo, editedPhoto, editedVideo, editedLivePhotoVideo

    public var isEdit: Bool {
        switch self {
        case .original, .livePhotoVideo: false
        case .editedPhoto, .editedVideo, .editedLivePhotoVideo: true
        }
    }

    /// From Apple's type numbers, which mean different things on an original and on an item. Type 2 on an original
    /// is a JPEG copy that Photos made of some PNG and GIF files in 2018 and 2019. It isn't worth keeping.
    init?(type: Int, onOriginal: Bool) {
        switch (type, onOriginal) {
        case (1, true): self = .original
        case (18, true): self = .livePhotoVideo
        case (2, false): self = .editedPhoto
        case (16, false): self = .editedVideo
        case (19, false): self = .editedLivePhotoVideo
        default: return nil
        }
    }
}

public struct CloudFile: Hashable, Sendable {
    public let fingerprint: Fingerprint
    public let kind: FileKind
    public let size: Int?
    /// The type identifier, such as `public.heic`.
    public let type: String?
}

/// A photo or video as iCloud's database describes it.
public struct CloudItem: Identifiable, Sendable {
    public let id: String
    public let fileName: String?
    public let taken: Date?
    public let timeZoneOffset: Int?
    public let isHidden: Bool
    public let isDeleted: Bool
    public let dateDeleted: Date?
    public let isEdited: Bool
    /// Those of its original, then its finished edit.
    public let files: [CloudFile]

    /// Hidden and deleted items aren't backed up.
    public var isVisible: Bool { !isHidden && !isDeleted }
}

/// The main library in iCloud, read from a copy of the database that Photos keeps of it. Shared Albums are left out.
public struct CloudLibrary: Sendable {
    public let items: [CloudItem]
    /// Files of originals that no item uses any more.
    public let unusedOriginals: Set<Fingerprint>
    /// Photos that a newer edit of the same item builds on.
    public let earlierEdits: Set<Fingerprint>
    /// When Photos last changed the database. The data is as new as this.
    public let modified: Date?
    /// Files that are listed without a usable fingerprint, so they can't be compared.
    public let unreadableFileCount: Int
    /// Visible items whose original isn't listed, so it wouldn't be backed up.
    public let missingOriginalCount: Int

    static func databaseURL(in library: URL) -> URL {
        library.appending(path: "resources/cpl/cloudsync.noindex/storage/store.cloudphotodb")
    }

    /// Copies the database first, and only works on the copy.
    public init(library: URL, temporary: URL = FileManager.default.temporaryDirectory) throws {
        let source = Self.databaseURL(in: library)
        do {
            _ = try FileManager.default.attributesOfItem(atPath: source.path(percentEncoded: false))
        } catch let error as CocoaError {
            throw error.code == .fileReadNoPermission ? BackupError.accessDenied : .notInICloud
        }
        try self.init(DatabaseCopy(of: source, in: temporary))
    }

    init(_ copy: DatabaseCopy) throws {
        try self.init(copy: copy.url, modified: copy.modified)
        withExtendedLifetime(copy) {}
    }

    /// A copy to keep for as long as it is needed.
    static func copyDatabase(of library: URL, in temporary: URL) throws -> DatabaseCopy {
        let source = databaseURL(in: library)
        guard FileManager.default.fileExists(atPath: source.path(percentEncoded: false)) else { throw BackupError.notInICloud }
        return try DatabaseCopy(of: source, in: temporary)
    }

    private init(copy: URL, modified: Date?) throws {
        let database: SQLiteDatabase
        do {
            database = try SQLiteDatabase(readOnly: copy)
            var results: [String] = []
            try database.query("PRAGMA integrity_check") { results.append($0.string(0) ?? "") }
            guard results == ["ok"] else { throw BackupError.damagedCopy }
        } catch is SQLiteError {
            throw BackupError.damagedCopy
        }
        do {
            try self.init(database, modified: modified)
        } catch let error as SQLiteError {
            throw BackupError.unknownFormat(error.message)
        }
    }

    private init(_ database: SQLiteDatabase, modified: Date?) throws {
        // The main library is the scope with the most items.
        var scope: Int?
        try database.query("""
            SELECT scopeIndex FROM cloudCache WHERE class = 'CPLAssetChange' GROUP BY 1 ORDER BY count(*) DESC LIMIT 1
            """) { scope = $0.int(0) }
        guard let scope else { throw BackupError.unknownFormat("It lists no photos or videos.") }

        var unreadable = 0
        func files(_ record: [String: Any], onOriginal: Bool) -> [CloudFile] {
            (record["res"] as? [[String: Any]] ?? []).compactMap { entry in
                guard let type = entry["rt"] as? Int, let kind = FileKind(type: type, onOriginal: onOriginal) else { return nil }
                let identity = entry["Idy"] as? [String: Any] ?? [:]
                guard let fingerprint = (identity["fgp"] as? String).flatMap({ Fingerprint($0) }) else {
                    unreadable += 1
                    return nil
                }
                return CloudFile(fingerprint: fingerprint, kind: kind, size: identity["sz"] as? Int, type: identity["fUTI"] as? String)
            }
        }

        var originals: [String: (name: String?, files: [CloudFile])] = [:]
        try Self.read("CPLMasterChange", scope, database) { id, _, record in
            originals[id] = (record["fNam"] as? String, files(record, onOriginal: true))
        }

        var items: [CloudItem] = []
        var used: Set<String> = []
        var earlier: Set<Fingerprint> = []
        var missing = 0
        try Self.read("CPLAssetChange", scope, database) { id, originalID, record in
            let original = originalID.flatMap { originals[$0] }
            if let originalID { used.insert(originalID) }
            func date(_ key: String) -> Date? { (record[key] as? Double).map(Date.init(timeIntervalSinceReferenceDate:)) }
            let item = CloudItem(
                id: id, fileName: original?.name, taken: date("asdt"), timeZoneOffset: record["tzof"] as? Int,
                isHidden: Self.isSet(record["hid"]), isDeleted: Self.isSet(record["trsh"]), dateDeleted: date("dadl"),
                isEdited: record["adj"] != nil,
                files: (original?.files ?? []) + files(record, onOriginal: false))
            if item.isVisible, !item.files.contains(where: { $0.kind == .original }) { missing += 1 }
            for entry in record["res"] as? [[String: Any]] ?? [] where entry["rt"] as? Int == 15 {
                if let value = (entry["Idy"] as? [String: Any])?["fgp"] as? String, let fingerprint = Fingerprint(value) {
                    earlier.insert(fingerprint)
                }
            }
            items.append(item)
        }

        self.items = items
        unusedOriginals = Set(originals.filter { !used.contains($0.key) }.values.flatMap { $0.files.map(\.fingerprint) })
        earlierEdits = earlier
        self.modified = modified
        unreadableFileCount = unreadable
        missingOriginalCount = missing
    }

    /// Fails if any record can't be unpacked: skipping one could make its files look deleted.
    private static func read(
        _ type: String, _ scope: Int, _ database: SQLiteDatabase, _ body: (String, String?, [String: Any]) -> Void
    ) throws {
        var unreadable = 0
        try database.query("""
            SELECT identifier, relatedIdentifier, serializedRecord FROM cloudCache WHERE class = '\(type)' AND scopeIndex = \(scope)
            """) { row in
            autoreleasepool {
                guard let id = row.string(0), let data = row.data(2),
                      let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let record = list["p"] as? [String: Any] else { return unreadable += 1 }
                body(id, row.string(1), record)
            }
        }
        if unreadable > 0 { throw BackupError.unknownFormat("\(unreadable) records couldn’t be read.") }
        try Task.checkCancellation()
    }

    private static func isSet(_ value: Any?) -> Bool { (value as? NSNumber)?.boolValue ?? (value != nil) }
}

/// What Photos on this Mac calls the items in iCloud, from a copy of its own database.
enum LocalItems {
    /// By the items' IDs in iCloud.
    static func ids(library: URL, temporary: URL) throws -> [String: [String]] {
        let copy = try DatabaseCopy(of: library.appending(path: "database/Photos.sqlite"), in: temporary)
        defer { withExtendedLifetime(copy) {} }
        var ids: [String: [String]] = [:]
        try SQLiteDatabase(readOnly: copy.url).query("""
            SELECT ZCLOUDASSETGUID, ZUUID FROM ZASSET WHERE ZCLOUDASSETGUID IS NOT NULL AND ZUUID IS NOT NULL
            """) { row in
            if let cloud = row.string(0), let local = row.string(1) { ids[cloud, default: []].append(local) }
        }
        return ids
    }
}

/// Which files are on this Mac rather than only in iCloud, from a copy of Photos' own database.
public enum LocalFiles {
    public static func fingerprints(
        library: URL, temporary: URL = FileManager.default.temporaryDirectory
    ) throws -> Set<Fingerprint> {
        let copy = try DatabaseCopy(of: library.appending(path: "database/Photos.sqlite"), in: temporary)
        defer { withExtendedLifetime(copy) {} }
        var found: Set<Fingerprint> = []
        // The subtypes are the same type numbers as in iCloud's database.
        try SQLiteDatabase(readOnly: copy.url).query("""
            SELECT DISTINCT ZFINGERPRINT FROM ZINTERNALRESOURCE
            WHERE ZLOCALAVAILABILITY = 1 AND ZDATASTORESUBTYPE IN (1, 2, 16, 18, 19) AND ZFINGERPRINT IS NOT NULL
            """) { row in
            if let fingerprint = row.string(0).flatMap({ Fingerprint($0) }) { found.insert(fingerprint) }
        }
        return found
    }
}
