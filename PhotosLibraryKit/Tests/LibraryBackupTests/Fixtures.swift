import Foundation
import SQLite3
@testable import LibraryBackup

/// A made-up fingerprint: `AB` and two characters that decide the folder, then the seed.
func fp(_ seed: String, _ folder: String = "Kq") -> String {
    "AB" + folder + String(repeating: "x", count: 24 - seed.count) + seed
}

func print(_ value: String) -> Fingerprint { Fingerprint(value)! }

struct DemoFile {
    var type: Int
    var fingerprint: String?
    var size: Int? = 100
    var format = "public.heic"

    var record: [String: Any] {
        var identity: [String: Any] = ["fUTI": format]
        identity["fgp"] = fingerprint
        identity["sz"] = size
        return ["rt": type, "Idy": identity]
    }
}

struct DemoItem {
    var id = UUID().uuidString
    /// The original's ID. Items with the same one share the original.
    var original: String
    var originalFiles: [DemoFile]
    var files: [DemoFile] = []
    var name = "IMG_0001.HEIC"
    var hidden = false
    var deleted = false
    var edited = false
    var scope = 2

    init(_ original: String, _ originalFiles: [DemoFile]? = nil, change: (inout DemoItem) -> Void = { _ in }) {
        self.original = original
        self.originalFiles = originalFiles ?? [DemoFile(type: 1, fingerprint: original)]
        change(&self)
    }
}

/// A temporary folder with a made-up library and, if asked for, a backup folder.
final class Demo {
    struct Failure: Error { let message: String }

    let root: URL
    var library: URL { root.appending(path: "Demo.photoslibrary") }
    var backup: URL { root.appending(path: "Backup") }
    var temporary: URL { root.appending(path: "tmp") }
    var database: URL { CloudLibrary.databaseURL(in: library) }
    private var connection: OpaquePointer?

    /// With `keepsOpen`, the newest changes stay in the -wal file, as while Photos is running.
    init(_ items: [DemoItem], unusedOriginals: [DemoItem] = [], keepsOpen: Bool = false) throws {
        root = FileManager.default.temporaryDirectory.appending(path: "LibraryBackupTests-" + UUID().uuidString)
        for folder in [database.deletingLastPathComponent(), temporary, library.appending(path: "database")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        guard sqlite3_open(database.path(percentEncoded: false), &connection) == SQLITE_OK else { throw Failure(message: "open") }
        try run("PRAGMA journal_mode = WAL")
        try run("""
            CREATE TABLE cloudCache (scopeIndex INTEGER, identifier TEXT, class TEXT, relatedIdentifier TEXT, serializedRecord DATA)
            """)
        var originals: Set<String> = []
        for item in items + unusedOriginals where originals.insert("\(item.scope) \(item.original)").inserted {
            try insert("CPLMasterChange", item.original, nil, item.scope,
                       ["fNam": item.name, "res": item.originalFiles.map(\.record)])
        }
        for item in items {
            var record: [String: Any] = ["asdt": 800_000_000.0, "tzof": 3600, "res": item.files.map(\.record)]
            if item.hidden { record["hid"] = true }
            if item.deleted { (record["trsh"], record["dadl"]) = (true, 800_100_000.0) }
            if item.edited { record["adj"] = ["adTy": "com.apple.photo"] }
            try insert("CPLAssetChange", item.id, item.original, item.scope, record)
        }
        if !keepsOpen { close() }
    }

    deinit {
        close()
        try? FileManager.default.removeItem(at: root)
    }

    func close() {
        sqlite3_close(connection)
        connection = nil
    }

    func run(_ sql: String) throws {
        guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else {
            throw Failure(message: String(cString: sqlite3_errmsg(connection)))
        }
    }

    func createPhotosDatabase(_ sql: String) throws {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open(library.appending(path: "database/Photos.sqlite").path(percentEncoded: false), &database) == SQLITE_OK,
              sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw Failure(message: "Photos.sqlite") }
    }

    private func insert(_ type: String, _ id: String, _ related: String?, _ scope: Int, _ record: [String: Any]) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: ["c": type, "p": record], format: .binary, options: 0)
        let hex = data.map { String(format: "%02x", $0) }.joined()
        try run("INSERT INTO cloudCache VALUES (\(scope), '\(id)', '\(type)', \(related.map { "'\($0)'" } ?? "NULL"), x'\(hex)')")
    }

    func read() throws -> CloudLibrary { try CloudLibrary(library: library, temporary: temporary) }

    /// Creates files in the backup folder, of the size that made-up files have by default.
    func addToBackup(_ paths: [String]) throws {
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        for path in paths {
            let file = backup.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: 100).write(to: file)
        }
    }

    func readBackup() throws -> BackupFolder {
        guard case .ready(let folder) = try BackupFolder.read(backup) else { throw Failure(message: "not ready") }
        return folder
    }

    func plan(known: [Fingerprint: BackupPlan.KnownFile] = [:]) throws -> BackupPlan {
        try BackupPlan(library: read(), folder: readBackup(), known: known)
    }
}

func path(_ fingerprint: String, _ ending: String = "heic") -> String {
    "files/\(print(fingerprint).folder)/\(print(fingerprint).fileStem).\(ending)"
}
