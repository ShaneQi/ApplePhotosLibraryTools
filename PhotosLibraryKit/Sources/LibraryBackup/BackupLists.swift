import Foundation
import UniformTypeIdentifiers

/// Writes the lists of a plan as CSV files.
public enum BackupLists {
    public enum SaveError: Error, LocalizedError, Equatable {
        case insideLibrary
        case insideBackup

        public var errorDescription: String? {
            switch self {
            case .insideLibrary: "The lists can’t be saved inside a Photos library."
            case .insideBackup: "The lists can’t be saved inside the backup folder."
            }
        }
    }

    /// Creates a new folder in `parent` for them and returns it. `local` are the files on this Mac, if known.
    public static func save(
        _ plan: BackupPlan, local: Set<Fingerprint>?, in parent: URL, library: URL, backup: URL, date: Date = .now
    ) throws -> URL {
        let path = parent.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        func contains(_ url: URL) -> Bool { path.starts(with: url.resolvingSymlinksInPath().standardizedFileURL.pathComponents) }
        if contains(library) || path.contains(where: { $0.hasSuffix(".photoslibrary") }) { throw SaveError.insideLibrary }
        if contains(backup) { throw SaveError.insideBackup }

        let name = "iCloud Backup Preview " + format(date, offset: nil, "yyyy-MM-dd HHmmss")
        let folder = parent.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for (name, rows) in lists(plan, local: local) {
            try Data(csv(rows).utf8).write(to: folder.appending(path: name), options: .withoutOverwriting)
        }
        return folder
    }

    static func lists(_ plan: BackupPlan, local: Set<Fingerprint>?) -> [(name: String, rows: [[String]])] {
        guard let difference = plan.difference else { return [("files-to-keep.csv", rows(plan.files, local))] }
        return [
            ("to-save.csv", rows(difference.toSave, local)),
            ("already-saved.csv", rows(difference.saved, local)),
            ("back-from-archive.csv", rows(difference.fromArchive, local)),
            ("to-archive.csv", archiveRows(difference.toArchive)),
            ("wrong-size.csv", rows(difference.wrongSize, local)),
            ("not-recorded.csv", archiveRows(difference.notRecorded)),
        ]
    }

    /// A file that several items use has a row for each.
    private static func rows(_ files: [BackupPlan.File], _ local: Set<Fingerprint>?) -> [[String]] {
        var rows = [["file_name", "taken", "what", "path", "size", "item_id", "fingerprint", "on_this_mac"]]
        for file in files {
            let path = path(for: file.file)
            let size = file.size.map { String($0) } ?? ""
            let here = local.map { $0.contains(file.id) ? "yes" : "no" } ?? ""
            for item in file.items {
                rows.append([item.fileName ?? "", taken(item), file.file.kind.listName, path, size, item.id, file.id.rawValue, here])
            }
        }
        return rows
    }

    /// `paths` says where each file is. Its ending could be from an earlier version of this app.
    static func savedRows(_ files: [BackupPlan.File], paths: [Fingerprint: String]) -> [[String]] {
        var rows = [["file_name", "taken", "what", "path", "size", "item_id", "fingerprint"]]
        for file in files {
            for item in file.items {
                rows.append([item.fileName ?? "", taken(item), file.file.kind.listName, paths[file.id] ?? "",
                             file.size.map { String($0) } ?? "", item.id, file.id.rawValue])
            }
        }
        return rows
    }

    static func missingRows(_ files: [(CloudItem, CloudFile, reason: String)]) -> [[String]] {
        [["file_name", "taken", "what", "size", "item_id", "fingerprint", "reason"]] + files.map { item, file, reason in
            [item.fileName ?? "", taken(item), file.kind.listName, file.size.map { String($0) } ?? "", item.id,
             file.fingerprint.rawValue, reason]
        }
    }

    /// `name` says where each file is: its path now, or its name in the archive.
    static func archiveRows(
        _ files: [BackupPlan.ArchivedFile], name: (BackupPlan.ArchivedFile) -> String = { $0.path }
    ) -> [[String]] {
        var rows = [["file_name", "taken", "what", "file", "item_id", "fingerprint", "reason", "deleted_on"]]
        for file in files {
            let kind = file.kind?.listName ?? ""
            let end = [file.fingerprint.rawValue, file.reason.listName]
            if file.items.isEmpty {
                let known = file.known
                rows.append([known?.fileName ?? "", known?.taken ?? "", kind, name(file), known?.itemID ?? ""] + end + [""])
            }
            for item in file.items {
                let deleted = item.dateDeleted.map { format($0, offset: nil, "yyyy-MM-dd") } ?? ""
                rows.append([item.fileName ?? "", taken(item), kind, name(file), item.id] + end + [deleted])
            }
        }
        return rows
    }

    /// Where the file goes in the backup folder.
    static func path(for file: CloudFile) -> String {
        let ending = file.type.flatMap { UTType($0)?.preferredFilenameExtension } ?? "bin"
        return "files/\(file.fingerprint.folder)/\(file.fingerprint.fileStem).\(ending)"
    }

    private static func taken(_ item: CloudItem) -> String {
        item.taken.map { format($0, offset: item.timeZoneOffset, "yyyy-MM-dd HH:mm") } ?? ""
    }

    private static func format(_ date: Date, offset: Int?, _ format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = offset.flatMap({ TimeZone(secondsFromGMT: $0) }) ?? .current
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    static func csv(_ rows: [[String]]) -> String {
        rows.map { $0.map(quoted).joined(separator: ",") + "\r\n" }.joined()
    }

    private static func quoted(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

extension FileKind {
    var listName: String {
        switch self {
        case .original: "original"
        case .livePhotoVideo: "Live Photo video"
        case .editedPhoto: "finished edited photo"
        case .editedVideo: "finished edited video"
        case .editedLivePhotoVideo: "edited Live Photo video"
        }
    }
}

extension BackupPlan.ArchiveReason {
    var listName: String {
        switch self {
        case .deleted: "deleted"
        case .hidden: "hidden"
        case .editReplaced: "replaced edit"
        case .editReverted: "reverted edit"
        case .unknown: "unknown"
        }
    }
}
