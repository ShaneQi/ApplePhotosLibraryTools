import Foundation

/// What earlier runs wrote in the backup folder about themselves.
public enum BackupRecords {
    static let completeName = "complete.txt"
    static let filesName = "files.csv"
    static let missingName = "missing.csv"
    static let notRecordedName = "not-recorded.csv"
    static let archivedName = "archived.csv"
    static let databaseName = "store.cloudphotodb"

    /// The newest run that finished.
    public struct Complete: Sendable {
        public let run: RunName
        public let visibleItemCount: Int?
        public let known: [Fingerprint: BackupPlan.KnownFile]
    }

    /// Nil if none has finished yet.
    public static func newestComplete(in folder: URL) throws -> Complete? {
        let database = folder.appending(path: "database")
        guard FileManager.default.fileExists(atPath: database.path(percentEncoded: false)) else { return nil }
        let runs = try FileManager.default.contentsOfDirectory(atPath: database.path(percentEncoded: false))
            .compactMap { RunName($0) }.sorted(by: >)
        for run in runs {
            let own = database.appending(path: run.description)
            guard FileManager.default.fileExists(atPath: own.appending(path: completeName).path(percentEncoded: false)) else { continue }
            let text = try String(contentsOf: own.appending(path: completeName), encoding: .utf8)
            let count = text.split(whereSeparator: \.isNewline).first { $0.hasPrefix("visible items: ") }
                .flatMap { Int($0.dropFirst("visible items: ".count)) }
            return Complete(run: run, visibleItemCount: count,
                            known: try files(in: Data(contentsOf: own.appending(path: filesName))))
        }
        return nil
    }

    private static func files(in csv: Data) throws -> [Fingerprint: BackupPlan.KnownFile] {
        let rows = parse(csv)
        guard let header = rows.first else { return [:] }
        func column(_ name: String) throws -> Int {
            guard let index = header.firstIndex(of: name) else { throw BackupStop("The last files.csv has no column “\(name)”.") }
            return index
        }
        let (name, taken, what, item, print) = try (column("file_name"), column("taken"), column("what"), column("item_id"), column("fingerprint"))
        let kinds = Dictionary(uniqueKeysWithValues: FileKind.allCases.map { ($0.listName, $0) })
        var known: [Fingerprint: BackupPlan.KnownFile] = [:]
        for row in rows.dropFirst() where row.count == header.count {
            guard let fingerprint = Fingerprint(row[print]), known[fingerprint] == nil, let kind = kinds[row[what]] else { continue }
            known[fingerprint] = .init(kind: kind, itemID: row[item], fileName: row[name], taken: row[taken])
        }
        return known
    }

    static func parse(_ data: Data) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field: [UInt8] = []
        var isQuoted = false
        var wasQuote = false
        func endField() {
            row.append(String(decoding: field, as: UTF8.self))
            field.removeAll(keepingCapacity: true)
        }
        for byte in data {
            if isQuoted {
                if byte == UInt8(ascii: "\"") { (isQuoted, wasQuote) = (false, true) } else { field.append(byte) }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""):
                // Two in a row inside quotes stand for one.
                if wasQuote { field.append(byte) }
                isQuoted = true
            case UInt8(ascii: ","): endField()
            case UInt8(ascii: "\r"): break
            case UInt8(ascii: "\n"):
                endField()
                rows.append(row)
                row = []
            default: field.append(byte)
            }
            wasQuote = false
        }
        if !field.isEmpty || !row.isEmpty {
            endField()
            rows.append(row)
        }
        return rows
    }
}
