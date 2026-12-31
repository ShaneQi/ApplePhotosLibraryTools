import AVFoundation
import PhotosLibraryKit

/// Downloads the full version of every item in a review that isn't on this Mac.
@MainActor @Observable
final class ReviewDownloads {
    enum State {
        case waiting
        case running(Double)
        case failed(String)
    }

    /// Items that still lack their full version. One that arrives is taken out.
    private(set) var states: [Asset.ID: State] = [:]
    private(set) var total = 0
    private(set) var failedCount = 0
    /// Set when the rest can't be downloaded either.
    private(set) var problem: String?
    /// Videos that Photos handed over without keeping them in the library.
    private(set) var videos: [Asset.ID: AVAsset] = [:]
    var isRunning: Bool { problem == nil && states.count > failedCount }

    private var waiting: [(index: Int, asset: Asset)] = []
    private var tasks: [Task<Void, Never>] = []
    private var workers = 0
    private let library: PhotosLibrary

    /// So that a large review can't fill the disk.
    private static let spaceToLeave: Int64 = 5_000_000_000

    init(library: PhotosLibrary) { self.library = library }

    /// Always continues with the item closest to the current one, so what the user looks at comes first.
    /// `offset` is where the first of the items is in the review. Can be called again for more items.
    func start(_ assets: [Asset], offset: Int = 0, current: @escaping @MainActor () -> Int) {
        tasks.append(Task {
            let missing = await Task.detached(priority: .userInitiated) { [library] in
                assets.enumerated().filter { library.fullURL(for: $0.element) == nil }.map { ($0.offset + offset, $0.element) }
            }.value
            guard !Task.isCancelled else { return }
            waiting += missing.map { (index: $0.0, asset: $0.1) }
            total += missing.count
            for (_, asset) in missing { states[asset.id] = .waiting }
            while workers < 3 {
                workers += 1
                tasks.append(Task {
                    while let asset = next(from: current) { await download(asset) }
                    workers -= 1
                })
            }
        })
    }

    func cancel() {
        tasks.forEach { $0.cancel() }
        waiting = []
    }

    private func next(from current: @MainActor () -> Int) -> Asset? {
        guard !Task.isCancelled, problem == nil else { return nil }
        let index = current()
        // Between two that are as close, the later one: people mostly move forward.
        guard let best = waiting.indices.min(by: { a, b in
            let (a, b) = (waiting[a].index - index, waiting[b].index - index)
            return (abs(a), -a) < (abs(b), -b)
        }) else { return nil }
        return waiting.remove(at: best).asset
    }

    private func download(_ asset: Asset) async {
        guard hasSpace(for: asset) else {
            problem = "There isn’t enough free space on this Mac to download the rest."
            return
        }
        states[asset.id] = .running(0)
        let progress: @MainActor (Double) -> Void = { [weak self] value in
            // Progress can still arrive after the end.
            if case .running = self?.states[asset.id] { self?.states[asset.id] = .running(value) }
        }
        do {
            // Photos keeps what it downloads in the library. If it didn't, hold on to what it handed over.
            if asset.kind.isVideo {
                let video = try await SystemPhotos.video(for: asset, in: library, progress: progress)
                if library.fullURL(for: asset) == nil { videos[asset.id] = video }
            } else {
                let data = try await SystemPhotos.imageData(for: asset, in: library, progress: progress)
                if library.fullURL(for: asset) == nil { try await ImageLoader.keep(data, for: asset) }
            }
            states[asset.id] = nil
        } catch {
            guard !Task.isCancelled else { return }
            states[asset.id] = .failed(error.localizedDescription)
            failedCount += 1
            if case SystemPhotos.Failure.accessDenied = error { problem = error.localizedDescription }
        }
    }

    private func hasSpace(for asset: Asset) -> Bool {
        let values = try? library.url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage else { return true }
        return free - Int64(asset.fileSize ?? 0) > Self.spaceToLeave
    }
}
