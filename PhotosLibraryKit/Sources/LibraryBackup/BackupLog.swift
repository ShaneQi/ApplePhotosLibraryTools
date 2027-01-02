import Foundation

public enum BackupStep: Int, CaseIterable, Sendable {
    case check = 1, copyDatabase, compare, bringBack, save, writeLists, archive, cleanUp, finish

    public var name: String {
        switch self {
        case .check: "Check"
        case .copyDatabase: "Copy database"
        case .compare: "Compare"
        case .bringBack: "Bring back"
        case .save: "Save files"
        case .writeLists: "Write lists"
        case .archive: "Archive"
        case .cleanUp: "Clean up"
        case .finish: "Finish"
        }
    }
}

/// The log of one run. Each line is written to a file on this Mac at once, so it is there even if the app or
/// the NAS goes away. The copy in the backup folder follows from that file.
public final class BackupLog: @unchecked Sendable {
    public enum Level: Int, CaseIterable, Comparable, Sendable {
        case detail, info, warning, error

        public var name: String {
            switch self {
            case .detail: "DETAIL"
            case .info: "INFO"
            case .warning: "WARNING"
            case .error: "ERROR"
            }
        }

        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    public struct Entry: Identifiable, Sendable {
        public let id: Int
        public let date: Date
        public let level: Level
        public let step: BackupStep
        public let message: String
    }

    public let url: URL
    private let lock = NSLock()
    private let handle: FileHandle
    private let formatter = ISO8601DateFormatter()
    private let now: @Sendable () -> Date
    private var step = BackupStep.check
    private var count = 0
    private var fresh: [Entry] = []
    private var failure: (any Error)?
    private var counts: [Level: Int] = [:]

    /// Fails if the file exists or can't be written.
    public init(_ url: URL, now: @escaping @Sendable () -> Date = { .now }) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url, options: .withoutOverwriting)
        handle = try FileHandle(forWritingTo: url)
        self.url = url
        self.now = now
        formatter.timeZone = .current
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    deinit { try? handle.close() }

    func begin(_ step: BackupStep) { lock.withLock { self.step = step } }

    func detail(_ message: String) { add(.detail, message) }
    func info(_ message: String) { add(.info, message) }
    func warning(_ message: String) { add(.warning, message) }
    func error(_ message: String) { add(.error, message) }

    private func add(_ level: Level, _ message: String) {
        lock.withLock {
            count += 1
            counts[level, default: 0] += 1
            // One line per event, whatever a file name or system message contains.
            let message = message.split(whereSeparator: \.isNewline).joined(separator: " ⏎ ")
            let entry = Entry(id: count, date: now(), level: level, step: step, message: message)
            // No more than a window can use, if nothing takes them.
            if fresh.count >= 20_000 { fresh.removeFirst(10_000) }
            fresh.append(entry)
            let line = "\(formatter.string(from: entry.date)) \(level.name.padding(toLength: 7, withPad: " ", startingAt: 0)) "
                + "[\(step.rawValue) \(step.name)] \(message)\n"
            do { try handle.write(contentsOf: Data(line.utf8)) } catch { failure = failure ?? error }
        }
    }

    /// The entries since the last call.
    public func takeNewEntries() -> [Entry] {
        lock.withLock {
            defer { fresh = [] }
            return fresh
        }
    }

    func count(_ level: Level) -> Int { lock.withLock { counts[level] ?? 0 } }

    /// Without a log, nothing may change.
    func check() throws {
        if let failure = lock.withLock({ failure }) { throw BackupStop("The log can’t be written. \(describe(failure))") }
    }
}

/// Ends a run.
struct BackupStop: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Everything the system says about an error.
func describe(_ error: any Error) -> String {
    if let stop = error as? BackupStop { return stop.message }
    if let error = error as? BackupError { return error.localizedDescription }
    if error is CancellationError { return "Stopped." }
    var parts: [String] = []
    var next: NSError? = error as NSError
    while let error = next, parts.count < 5 {
        parts.append("\(error.localizedDescription) (\(error.domain) \(error.code))")
        next = error.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return parts.joined(separator: " Because: ")
}

func sizeText(_ bytes: Int) -> String {
    bytes >= 1_000_000_000 ? String(format: "%.2f GB", Double(bytes) / 1e9)
        : bytes >= 1_000_000 ? String(format: "%.1f MB", Double(bytes) / 1e6) : "\(bytes) bytes"
}

func durationText(_ seconds: Double) -> String {
    let whole = Int(seconds)
    return seconds < 60 ? String(format: "%.1f s", seconds)
        : whole < 3600 ? "\(whole / 60) min \(whole % 60) s" : "\(whole / 3600) h \(whole / 60 % 60) min"
}
