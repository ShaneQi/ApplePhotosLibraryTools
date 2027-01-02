import Foundation

/// What a backup of the library would do: which files it holds, and how that differs from the backup folder.
public struct BackupPlan: Sendable {
    /// A file to keep, once however many items use it.
    public struct File: Sendable, Identifiable {
        public let file: CloudFile
        /// The visible items that use it.
        public internal(set) var items: [CloudItem]
        public internal(set) var size: Int?
        public var id: Fingerprint { file.fingerprint }
    }

    public enum ArchiveReason: String, CaseIterable, Sendable {
        case deleted, hidden, editReplaced, editReverted, unknown
    }

    public struct ArchivedFile: Sendable, Identifiable {
        public let fingerprint: Fingerprint
        /// Where it is now, inside the backup folder.
        public let path: String
        public let reason: ArchiveReason
        public let kind: FileKind?
        /// The hidden or deleted items that use it, if they are still known.
        public let items: [CloudItem]
        /// What an earlier backup recorded about it.
        public let known: KnownFile?
        public var id: Fingerprint { fingerprint }
    }

    /// What an earlier backup recorded about a file. iCloud's database no longer has a replaced edit, or an
    /// item that is gone for good.
    public struct KnownFile: Sendable {
        public let kind: FileKind
        public let itemID: String
        public let fileName: String
        public let taken: String

        public init(kind: FileKind, itemID: String, fileName: String = "", taken: String = "") {
            self.kind = kind
            self.itemID = itemID
            self.fileName = fileName
            self.taken = taken
        }
    }

    public struct Difference: Sendable {
        public var toSave: [File] = []
        public var saved: [File] = []
        /// Their name is right but their size isn't, so they are damaged or still being copied. They are never
        /// replaced.
        public var wrongSize: [File] = []
        public var toArchive: [ArchivedFile] = []
        /// Nothing uses them, but no earlier backup recorded them either, so something else put them there. They
        /// are left alone.
        public var notRecorded: [ArchivedFile] = []
        /// Needed again, and still in the archive, so they don't have to be downloaded.
        public var fromArchive: [File] = []
    }

    /// All files to keep.
    public let files: [File]
    let keptFingerprints: Set<Fingerprint>
    public let visibleItemCount: Int
    public let hiddenItemCount: Int
    /// In Recently Deleted. An item that is also hidden only counts here.
    public let deletedItemCount: Int
    /// Visible edited items without a finished file, such as slow-mo videos. Their originals are kept.
    public let editedWithoutFileCount: Int
    /// Nil without a backup folder to compare with.
    public let difference: Difference?

    /// `folder` is nil if it couldn't be read. That is not the same as an empty one.
    public init(library: CloudLibrary, folder: BackupFolder?, known: [Fingerprint: KnownFile] = [:]) {
        var files: [File] = []
        var index: [Fingerprint: Int] = [:]
        var skipped: [Fingerprint: (kind: FileKind, items: [CloudItem])] = [:]
        for item in library.items {
            var own: Set<Fingerprint> = []
            for file in item.files where own.insert(file.fingerprint).inserted {
                if !item.isVisible {
                    skipped[file.fingerprint, default: (file.kind, [])].items.append(item)
                } else if let i = index[file.fingerprint] {
                    files[i].items.append(item)
                    files[i].size = files[i].size ?? file.size
                } else {
                    index[file.fingerprint] = files.count
                    files.append(File(file: file, items: [item], size: file.size))
                }
            }
        }
        self.files = files
        keptFingerprints = Set(index.keys)
        visibleItemCount = library.items.count(where: \.isVisible)
        hiddenItemCount = library.items.count { $0.isHidden && !$0.isDeleted }
        deletedItemCount = library.items.count(where: \.isDeleted)
        editedWithoutFileCount = library.items.count { $0.isVisible && $0.isEdited && !$0.files.contains(where: \.kind.isEdit) }

        guard let folder else {
            difference = nil
            return
        }
        var difference = Difference()
        for file in files {
            if folder.files[file.id] != nil {
                if let size = folder.sizes[file.id], let expected = file.size, size != expected {
                    difference.wrongSize.append(file)
                } else {
                    difference.saved.append(file)
                }
            } else if folder.archived[file.id] != nil {
                difference.fromArchive.append(file)
            } else {
                difference.toSave.append(file)
            }
        }
        let gone = folder.files.filter { index[$0.key] == nil }.sorted { $0.value < $1.value }
        if !gone.isEmpty {
            let items = Dictionary(library.items.map { ($0.id, $0) }) { first, _ in first }
            let unused = gone.map { fingerprint, path in
                let users = skipped[fingerprint]
                let reason: ArchiveReason
                if let users {
                    // A hidden item that isn't deleted still needs the file, so that says more.
                    reason = users.items.contains { !$0.isDeleted } ? .hidden : .deleted
                } else if library.unusedOriginals.contains(fingerprint) {
                    reason = .deleted
                } else if library.earlierEdits.contains(fingerprint) {
                    reason = .editReplaced
                } else if let file = known[fingerprint] {
                    if let item = items[file.itemID] {
                        reason = !file.kind.isEdit ? .unknown : item.isEdited ? .editReplaced : .editReverted
                    } else {
                        reason = .deleted
                    }
                } else {
                    reason = .unknown
                }
                return ArchivedFile(fingerprint: fingerprint, path: path, reason: reason,
                                    kind: users?.kind ?? known[fingerprint]?.kind, items: users?.items ?? [], known: known[fingerprint])
            }
            difference.toArchive = unused.filter { $0.known != nil }
            difference.notRecorded = unused.filter { $0.known == nil }
        }
        self.difference = difference
    }

    // MARK: - Warnings

    public enum Warning: Sendable, Equatable {
        case largeArchive(Int)
        case wrongSize(Int)
        case fewerItems(now: Int, before: Int)
        case unreadableFiles(Int)
        case missingOriginals(Int)
    }

    /// About 1% of the backup when this was planned.
    public static let largeArchiveCount = 200

    /// `before` is the number of visible items the last time.
    public func warnings(library: CloudLibrary, before: Int?) -> [Warning] {
        var warnings: [Warning] = []
        if let count = difference?.toArchive.count, count > Self.largeArchiveCount { warnings.append(.largeArchive(count)) }
        if let count = difference?.wrongSize.count, count > 0 { warnings.append(.wrongSize(count)) }
        // 5% fewer. An ordinary clean-up stays below that.
        if let before, visibleItemCount * 20 < before * 19 { warnings.append(.fewerItems(now: visibleItemCount, before: before)) }
        if library.unreadableFileCount > 0 { warnings.append(.unreadableFiles(library.unreadableFileCount)) }
        if library.missingOriginalCount > 0 { warnings.append(.missingOriginals(library.missingOriginalCount)) }
        return warnings
    }
}

/// The number and total size of some files.
public struct FileTotal: Sendable, Equatable {
    public var count = 0
    public var bytes = 0
    /// Files whose size iCloud's database doesn't say, which `bytes` leaves out.
    public var unknownSizeCount = 0

    public init(_ files: some Sequence<BackupPlan.File>) {
        for file in files {
            count += 1
            if let size = file.size { bytes += size } else { unknownSizeCount += 1 }
        }
    }
}
