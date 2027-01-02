import Foundation
import PhotosLibraryKit

public enum BackupError: Error, LocalizedError, Equatable {
    case notInICloud
    case accessDenied
    case busyDatabase
    case damagedCopy
    case unknownFormat(String)

    public var errorDescription: String? {
        switch self {
        case .notInICloud: "This library has no iCloud Photos database."
        case .accessDenied: "macOS didn’t allow access to this Photos library."
        case .busyDatabase: "Photos was changing its database while it was being copied. Close Photos and try again."
        case .damagedCopy: "The copy of the iCloud database isn’t complete, probably because Photos was changing it. Close Photos and try again."
        case .unknownFormat(let detail): "The iCloud database isn’t in the expected format. \(detail)"
        }
    }
}

/// A private copy of one of Photos' databases and its newest changes (`-wal`), removed when this is released.
/// The database in the library is only ever copied, never opened with SQLite, which could write beside it.
final class DatabaseCopy {
    let url: URL
    /// When Photos last wrote to the database.
    let modified: Date?
    private let folder: URL

    private static let prefix = "PhotosLibraryTools-database-"

    /// `temporary` should be on the same disk as the library, where a copy takes no time or space.
    init(of source: URL, in temporary: URL = FileManager.default.temporaryDirectory) throws {
        let files = FileManager.default
        Self.removeLeftovers(in: temporary)
        folder = temporary.appending(path: Self.prefix + UUID().uuidString, directoryHint: .isDirectory)
        url = folder.appending(path: source.lastPathComponent)
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            modified = try Self.copy(source, to: url)
        } catch {
            try? files.removeItem(at: folder)
            if let error = error as? CocoaError, error.code == .fileReadNoPermission { throw BackupError.accessDenied }
            throw error
        }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// The two files only belong together if Photos didn't move changes from one to the other in between.
    private static func copy(_ source: URL, to target: URL) throws -> Date? {
        let files = FileManager.default
        let (wal, walCopy) = (companion(source), companion(target))
        for attempt in 0..<5 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.5) }
            try Task.checkCancellation()
            for file in [target, walCopy] where exists(file) { try files.removeItem(at: file) }
            let before = try state(source, wal)
            do {
                try files.copyItem(at: source, to: target)
                if exists(wal) { try files.copyItem(at: wal, to: walCopy) }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                continue // The -wal file went away.
            }
            if try state(source, wal) == before { return [before.modified, modified(wal)].compactMap { $0 }.max() }
        }
        throw BackupError.busyDatabase
    }

    private struct State: Equatable {
        var size: UInt64
        var modified: Date?
        /// Changes when Photos starts the -wal file over. Changes added at its end don't matter.
        var walHeader: Data?
    }

    private static func state(_ source: URL, _ wal: URL) throws -> State {
        let attributes = try FileManager.default.attributesOfItem(atPath: source.path(percentEncoded: false))
        var header: Data?
        if exists(wal) {
            let handle = try FileHandle(forReadingFrom: wal)
            defer { try? handle.close() }
            header = try handle.read(upToCount: 32)
        }
        return State(size: (attributes[.size] as? NSNumber)?.uint64Value ?? 0,
                     modified: attributes[.modificationDate] as? Date, walHeader: header)
    }

    private static func companion(_ url: URL) -> URL { URL(filePath: url.path(percentEncoded: false) + "-wal") }

    private static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    private static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)))?[.modificationDate] as? Date
    }

    /// Copies left by a crash hold names and places, so they shouldn't stay around. Recent ones may be in use.
    private static func removeLeftovers(in temporary: URL) {
        let files = FileManager.default
        for name in (try? files.contentsOfDirectory(atPath: temporary.path(percentEncoded: false))) ?? [] where name.hasPrefix(prefix) {
            let folder = temporary.appending(path: name)
            if let date = modified(folder), date.timeIntervalSinceNow < -86_400 { try? files.removeItem(at: folder) }
        }
    }
}
