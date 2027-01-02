import Foundation

/// The only thing that changes the backup folder. All paths are inside it, and it refuses any other, any that
/// goes through a link, and anything that would replace a file.
final class BackupStore: Sendable {
    enum Failure: Error, LocalizedError, Equatable {
        case outside(String), link(String), exists(String), notEmpty(String), insideLibrary

        var errorDescription: String? {
            switch self {
            case .outside(let path): "“\(path)” isn’t a place the backup may change."
            case .link(let path): "“\(path)” is or goes through a link, so it was left alone."
            case .exists(let path): "“\(path)” exists already. Nothing was replaced."
            case .notEmpty(let path): "“\(path)” isn’t empty."
            case .insideLibrary: "The backup folder can’t be a Photos library, or inside one."
            }
        }
    }

    static let documents = ["README.md", "MANUAL.md", "icloud_db.py"]
    static let lockName = ".backup-running"
    private static let folders: Set = ["files", "archive", "database", "logs"]

    let root: URL
    private let identity: [UInt64]

    /// Creates the folder if it is missing, but not the one it is in.
    init(_ url: URL) throws {
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
        let root = parent.appending(path: url.lastPathComponent, directoryHint: .isDirectory)
        if root.pathComponents.contains(where: { $0.lowercased().hasSuffix(".photoslibrary") }) { throw Failure.insideLibrary }
        let path = root.path(percentEncoded: false)
        if Self.status(path) == nil { try Self.call(path) { mkdir($0, 0o755) } }
        guard let status = Self.status(path), status.st_mode & S_IFMT == S_IFDIR else { throw Failure.link(path) }
        self.root = root
        identity = Self.identity(status)
    }

    /// Whether the folder is still the same one. It isn't if the NAS went away.
    var isConnected: Bool { Self.status(root.path(percentEncoded: false)).map(Self.identity) == identity }

    private static func identity(_ status: stat) -> [UInt64] { [UInt64(bitPattern: Int64(status.st_dev)), status.st_ino] }

    // MARK: - Reading

    func url(_ path: String) -> URL { root.appending(path: path) }

    func exists(_ path: String) throws -> Bool { Self.status(try checked(path)) != nil }

    func isFolder(_ path: String) throws -> Bool {
        Self.status(try checked(path)).map { $0.st_mode & S_IFMT == S_IFDIR } ?? false
    }

    /// Empty if the folder doesn't exist.
    func names(in path: String) throws -> [String] {
        guard try exists(path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: checked(path)).sorted()
    }

    func read(_ path: String) throws -> Data { try Data(contentsOf: URL(filePath: checked(path))) }

    // MARK: - Changing

    func createFolder(_ path: String) throws {
        var partial = ""
        for part in path.split(separator: "/") {
            partial += (partial.isEmpty ? "" : "/") + part
            let full = try checked(partial)
            if Self.status(full) == nil, mkdir(full, 0o755) != 0, errno != EEXIST { throw Self.error(full) }
            guard try isFolder(partial) else { throw Failure.exists(partial) }
        }
    }

    /// Writes a new file.
    func write(_ data: Data, to path: String) throws {
        let handle = try create(path)
        defer { try? handle.close() }
        try handle.write(contentsOf: data)
        try handle.synchronize()
    }

    /// Copies a file here under a temporary name, reads it back, and gives it its name if nothing changed on
    /// the way.
    func add(_ source: URL, as path: String, fingerprint: Fingerprint) throws {
        let unfinished = Self.unfinishedPath(path)
        if try exists(path) { throw Failure.exists(path) }
        if try exists(unfinished) { try remove(unfinished) }
        do {
            try copy(source, to: unfinished)
            let written = try Fingerprint(contentsOf: url(unfinished))
            guard written == fingerprint else {
                throw BackupStop("The copy in the backup folder has fingerprint \(written.rawValue) instead of \(fingerprint.rawValue).")
            }
            try move(unfinished, to: path)
        } catch {
            try? remove(unfinished)
            throw error
        }
    }

    func copy(_ source: URL, to path: String) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try create(path)
        defer { try? output.close() }
        while try autoreleasepool(invoking: {
            try Task.checkCancellation()
            guard let data = try input.read(upToCount: 4 << 20), !data.isEmpty else { return false }
            try output.write(contentsOf: data)
            return true
        }) {}
        try output.synchronize()
    }

    /// Only renames, so a file is never in two places or in none.
    func move(_ path: String, to target: String) throws {
        let (from, to) = (try checked(path), try checked(target))
        guard Self.status(to) == nil else { throw Failure.exists(target) }
        guard let status = Self.status(from), status.st_mode & S_IFMT == S_IFREG else { throw Failure.link(path) }
        if rename(from, to) != 0 { throw Self.error(from) }
    }

    /// Removes one file, never a folder.
    func remove(_ path: String) throws {
        try Self.call(try checked(path)) { unlink($0) }
    }

    func removeEmptyFolder(_ path: String) throws {
        let full = try checked(path)
        if rmdir(full) != 0 { throw errno == ENOTEMPTY || errno == EEXIST ? Failure.notEmpty(path) : Self.error(full) }
    }

    /// The read-me files and the log's copy are the only files that are ever replaced.
    func replace(_ path: String, with data: Data) throws {
        guard Self.documents.contains(path) || (path.hasPrefix("logs/") && path.hasSuffix(".log")) else { throw Failure.outside(path) }
        let unfinished = Self.unfinishedPath(path)
        if try exists(unfinished) { try remove(unfinished) }
        try write(data, to: unfinished)
        if rename(try checked(unfinished), try checked(path)) != 0 { throw Self.error(path) }
    }

    // MARK: - Checks

    static let unfinishedPrefix = ".unfinished-"

    static func unfinishedPath(_ path: String) -> String {
        let parts = path.split(separator: "/").map(String.init)
        return (parts.dropLast() + [unfinishedPrefix + parts.last!]).joined(separator: "/")
    }

    private func create(_ path: String) throws -> FileHandle {
        let full = try checked(path)
        let descriptor = open(full, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        guard descriptor >= 0 else { throw errno == EEXIST ? Failure.exists(path) : Self.error(full) }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    /// The full path, if the backup may use it.
    private func checked(_ path: String) throws -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let known = Self.folders.contains(parts[0]) || parts.count == 1
            && (Self.documents + Self.documents.map { Self.unfinishedPrefix + $0 } + [Self.lockName]).contains(parts[0])
        guard known, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains("\0") }) else {
            throw Failure.outside(path)
        }
        var full = root.path(percentEncoded: false)
        if full.hasSuffix("/") { full.removeLast() }
        for (index, part) in parts.enumerated() {
            full += "/" + part
            guard let status = Self.status(full) else { continue }
            let type = status.st_mode & S_IFMT
            if type == S_IFLNK || index < parts.count - 1 && type != S_IFDIR { throw Failure.link(path) }
        }
        return full
    }

    private static func status(_ path: String) -> stat? {
        var status = stat()
        return lstat(path, &status) == 0 ? status : nil
    }

    private static func call(_ path: String, _ body: (String) -> Int32) throws {
        if body(path) != 0 { throw error(path) }
    }

    private static func error(_ path: String) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: path])
    }
}
