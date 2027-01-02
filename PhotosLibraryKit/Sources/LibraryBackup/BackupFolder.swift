import Foundation

/// The files in a backup folder, known only by their names and sizes. Nothing here writes to it or opens a file in it.
///
///     files/<third and fourth character>/<fingerprint>.<ending>
///     archive/<date_time of a run>/<fingerprint>.<ending>
public struct BackupFolder: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// The disk or NAS it is on isn't connected.
        case notReachable(volume: String)
        case notCreated
        case unreadable(String)
        case ready(BackupFolder)
    }

    /// Paths inside the backup folder.
    public internal(set) var files: [Fingerprint: String] = [:]
    /// The newest copy, for a file that was archived more than once.
    public internal(set) var archived: [Fingerprint: String] = [:]
    public internal(set) var sizes: [Fingerprint: Int] = [:]
    /// Files in `files` whose name or folder isn't as expected. They don't count as saved.
    public internal(set) var unexpected: [String] = []
    /// Files that an interrupted run was still copying.
    public internal(set) var unfinished: [String] = []

    public init() {}

    public static let defaultURL = URL(filePath: "/Volumes/Vault/Photos/iCloudPhotosLibrary", directoryHint: .isDirectory)

    public static func read(_ url: URL) throws -> State {
        if let volume = missingVolume(of: url) { return .notReachable(volume: volume) }
        do {
            return .ready(try BackupFolder(contentsOf: url))
        } catch let error as CocoaError {
            // If the NAS was disconnected meanwhile, its folder is missing too.
            if let volume = missingVolume(of: url) { return .notReachable(volume: volume) }
            let exists = FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
            if !exists, error.code == .fileReadNoSuchFile { return .notCreated }
            return .unreadable(error.localizedDescription)
        }
    }

    /// Any folder that can't be listed fails the whole: its files would look as if they weren't saved.
    private init(contentsOf url: URL) throws {
        let top = try Self.names(in: url)
        if top.contains("files") {
            for folder in try Self.names(in: url.appending(path: "files")) {
                try Task.checkCancellation()
                guard let found = try Self.sizes(in: url.appending(path: "files/\(folder)")) else {
                    unexpected.append("files/\(folder)")
                    continue
                }
                for (name, size) in found {
                    if name.hasPrefix(BackupStore.unfinishedPrefix) {
                        unfinished.append("files/\(folder)/\(name)")
                    } else if let fingerprint = Fingerprint(fileName: name), fingerprint.folder == folder {
                        files[fingerprint] = "files/\(folder)/\(name)"
                        sizes[fingerprint] = size
                    } else {
                        unexpected.append("files/\(folder)/\(name)")
                    }
                }
            }
        }
        if top.contains("archive") {
            // Named by date, so the newest comes last.
            for run in try Self.names(in: url.appending(path: "archive")).sorted() {
                try Task.checkCancellation()
                for name in try Self.sizes(in: url.appending(path: "archive/\(run)"))?.keys.sorted() ?? [] {
                    if let fingerprint = Fingerprint(fileName: name) { archived[fingerprint] = "archive/\(run)/\(name)" }
                }
            }
        }
    }

    private static func names(in folder: URL) throws -> [String] {
        // The system and the NAS add their own, such as .DS_Store and @eaDir.
        try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).filter { !isSystem($0) }
    }

    private static func isSystem(_ name: String) -> Bool {
        name == ".DS_Store" || name.hasPrefix("._") || name.hasPrefix("@") || name.hasPrefix("#")
    }

    /// The files in a folder with their sizes. Nil if it is a file itself, or a link, which is never followed.
    private static func sizes(in folder: URL) throws -> [String: Int?]? {
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: folder.path(percentEncoded: false))) != nil { return nil }
        do {
            // Asks for the sizes together with the names, which is much faster on a NAS.
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
            return Dictionary(uniqueKeysWithValues: files.filter { !isSystem($0.lastPathComponent) }.map {
                ($0.lastPathComponent, (try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize)
            })
        } catch {
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: folder.path(percentEncoded: false), isDirectory: &isFolder), !isFolder.boolValue {
                return nil
            }
            throw error
        }
    }

    /// The name of the volume, if this is on one that isn't mounted. Its folder in /Volumes can be left behind
    /// empty, so that it exists isn't enough.
    private static func missingVolume(of url: URL) -> String? {
        let parts = url.standardizedFileURL.pathComponents
        guard parts.count > 2, parts[1] == "Volumes" else { return nil }
        let volume = "/Volumes/\(parts[2])"
        func device(_ path: String) -> Int? {
            (try? FileManager.default.attributesOfItem(atPath: path))?[.systemNumber] as? Int
        }
        // A link in /Volumes is the startup disk.
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: volume)) != nil { return nil }
        guard let mounted = device(volume), mounted != device("/Volumes") else { return parts[2] }
        return nil
    }
}
