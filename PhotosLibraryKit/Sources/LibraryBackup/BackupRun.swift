import Foundation

/// Where the files come from: Photos, or something made up in tests.
public protocol FileSource: Sendable {
    /// Checks that files can be fetched, before anything is changed. Returns lines for the log.
    func prepare() async throws -> [String]
    /// The files that could be the one wanted, likeliest first. Their fingerprints decide.
    func candidates(for request: FileRequest) async throws -> [FileCandidate]
}

public struct FileRequest: Sendable {
    public let file: CloudFile
    /// What Photos on this Mac calls the items that use it.
    public let localIDs: [String]
}

public struct FileCandidate: Sendable {
    public let description: String
    /// Writes it to a new file.
    public let fetch: @Sendable (URL) async throws -> Void

    public init(description: String, fetch: @escaping @Sendable (URL) async throws -> Void) {
        self.description = description
        self.fetch = fetch
    }
}

/// Trying again won't help.
public struct FileNotAvailable: Error, LocalizedError {
    public let errorDescription: String?
    public init(_ reason: String) { errorDescription = reason }
}

public enum BackupQuestion: Sendable, Equatable {
    case closePhotos
    case largeArchive(Int)
    case fewerItems(now: Int, before: Int)
    /// Files or originals that iCloud's list doesn't describe fully, which could make others look unused.
    case incompleteList(Int)
}

public enum BackupAnswer: String, Sendable {
    case goOn = "go on"
    /// Saves what is new, without moving or removing anything.
    case saveOnly = "only save new files"
    case stop
}

public struct BackupProgress: Sendable, Equatable {
    public var step = BackupStep.check
    public var fileCount = 0
    public var totalFileCount = 0
    public var bytes = 0
    public var totalBytes = 0
    public var failureCount = 0

    public init() {}
}

public enum BackupOutcome: Sendable, Equatable {
    case complete
    /// New files were saved, but something is missing, so nothing was archived or removed.
    case incomplete(String)
    case stopped
    case failed(String)
}

/// Lets the user pause and continue a run. Stopping is cancelling its task.
public final class BackupPause: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    public init() {}

    public var isPaused: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

public struct BackupOptions: Sendable {
    public var library: URL
    public var folder: URL
    /// For the logs on this Mac.
    public var logFolder: URL
    public var temporary = FileManager.default.temporaryDirectory
    /// Only saves this many files, as a trial. Such a run never archives or removes anything.
    public var limit: Int?
    /// Shown at the start of the log.
    public var details: [String] = []
    public var retryWaits: [Double] = [3, 15, 60]
    public var workerCount = 3
    /// What stays free on this Mac.
    public var minimumFreeBytes = 20_000_000_000
    public var now: @Sendable () -> Date = { .now }
    public var freeBytes: @Sendable (URL) -> Int? = { url in
        (try? FileManager.default.attributesOfFileSystem(forPath: url.path(percentEncoded: false)))?[.systemFreeSize] as? Int
    }

    public init(library: URL, folder: URL, logFolder: URL) {
        self.library = library
        self.folder = folder
        self.logFolder = logFolder
    }
}

/// One backup. It can stop at any point: files that are saved stay saved, and the next run compares again and
/// continues. Only a run that saved everything archives, cleans up and counts as complete.
public struct BackupRun: Sendable {
    public typealias Ask = @Sendable (BackupQuestion) async -> BackupAnswer

    public static let largeArchiveCount = BackupPlan.largeArchiveCount
    /// So many in a row mean that something is wrong with more than these files.
    static let failureLimit = 20

    public let log: BackupLog
    public let name: RunName
    let options: BackupOptions
    let source: any FileSource
    let pause: BackupPause
    let isPhotosOpen: @Sendable () async -> Bool
    let ask: Ask
    let report: @Sendable (BackupProgress) -> Void

    /// Starts the log. Fails if that can't be written.
    public init(
        _ options: BackupOptions, source: any FileSource, pause: BackupPause = BackupPause(),
        isPhotosOpen: @escaping @Sendable () async -> Bool, ask: @escaping Ask,
        report: @escaping @Sendable (BackupProgress) -> Void = { _ in }
    ) throws {
        (self.options, self.source, self.pause) = (options, source, pause)
        (self.isPhotosOpen, self.ask, self.report) = (isPhotosOpen, ask, report)
        // Two runs in the same minute can't have the same name.
        var name = RunName(options.now())
        func isTaken(_ name: RunName) -> Bool {
            ([options.logFolder.appending(path: "\(name).log")]
                + ["database/\(name)", "archive/\(name)", "logs/\(name).log"].map { options.folder.appending(path: $0) })
                .contains { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
        }
        while isTaken(name) { name = RunName(name.date.addingTimeInterval(60)) }
        self.name = name
        log = try BackupLog(options.logFolder.appending(path: "\(name).log"), now: options.now)
    }

    public func run() async -> BackupOutcome {
        let start = options.now()
        log.info("Backup \(name) started.")
        for line in options.details { log.info(line) }
        log.info("Library: \(options.library.path(percentEncoded: false))")
        log.info("Backup folder: \(options.folder.path(percentEncoded: false))")
        log.info("Log on this Mac: \(log.url.path(percentEncoded: false))")
        log.info("Settings: \(options.workerCount) files at a time, new tries after \(options.retryWaits.map { durationText($0) }.joined(separator: ", ")), "
            + "\(sizeText(options.minimumFreeBytes)) stay free on this Mac, more than \(Self.largeArchiveCount) files to archive needs an OK.")
        if let limit = options.limit { log.info("This is a trial that saves at most \(limit) files. It won’t archive or remove anything.") }

        let session = BackupSession(self)
        let outcome: BackupOutcome
        do {
            try await session.work()
            outcome = session.problem.map(BackupOutcome.incomplete) ?? .complete
        } catch where Task.isCancelled || error is CancellationError {
            log.warning("The backup was stopped. Saved files stay saved, and the next backup continues from there.")
            outcome = .stopped
        } catch {
            log.error("The backup ended early. \(describe(error))")
            outcome = .failed(describe(error))
        }
        session.summarize(outcome, seconds: options.now().timeIntervalSince(start))
        return outcome
    }
}
