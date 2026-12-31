import AVFoundation
import Photos
import PhotosLibraryKit

/// What needs Photos itself, through PhotoKit: deleting items, and downloading them from iCloud.
/// Going through Photos keeps the library and iCloud in step.
enum SystemPhotos {
    enum Failure: LocalizedError {
        case notSystemLibrary, accessDenied, notAvailable

        var errorDescription: String? {
            switch self {
            case .notSystemLibrary: "macOS only lets apps change or download items in the System Photo Library, and this library isn’t the one."
            case .accessDenied: "In System Settings, give Photos Library Tools full access under Privacy & Security > Photos, then try again."
            case .notAvailable: "Photos doesn’t make this item available to other apps."
            }
        }
    }

    enum DeletionOutcome {
        case cancelled
        /// `skipped` are the ones Photos doesn't let this app delete.
        case deleted(skipped: [Asset])
    }

    /// PhotoKit always works on the system library, whatever library the app has open. A copy of that
    /// library has the same identifiers, so without this check a review of the copy would delete from
    /// the real one. There is no public way to ask, and if this one goes away the answer is no.
    static func isSystemLibrary(_ library: PhotosLibrary) -> Bool {
        let selector = NSSelectorFromString("systemPhotoLibraryURL")
        guard PHPhotoLibrary.responds(to: selector),
              let system = PHPhotoLibrary.perform(selector)?.takeUnretainedValue() as? URL else { return false }
        func path(_ url: URL) -> String {
            url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
                .trimmingCharacters(in: ["/"])
        }
        return path(system) == path(library.url)
    }

    /// The matching PhotoKit assets by identifier. Ones Photos doesn't share are missing.
    private static func fetch(_ assets: [Asset], in library: PhotosLibrary) async throws -> [Asset.ID: PHAsset] {
        guard isSystemLibrary(library) else { throw Failure.notSystemLibrary }
        guard await PHPhotoLibrary.requestAuthorization(for: .readWrite) == .authorized else { throw Failure.accessDenied }
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.includeAllBurstAssets = true
        options.includeAssetSourceTypes = [.typeUserLibrary, .typeCloudShared, .typeiTunesSynced]
        var found: [Asset.ID: PHAsset] = [:]
        PHAsset.fetchAssets(withLocalIdentifiers: assets.map { "\($0.id)/L0/001" }, options: options)
            .enumerateObjects { asset, _, _ in found[String(asset.localIdentifier.prefix { $0 != "/" })] = asset }
        return found
    }

    // MARK: - Deleting

    /// Moves items to Recently Deleted. macOS asks the user to confirm every time.
    static func delete(_ assets: [Asset], from library: PhotosLibrary) async throws -> DeletionOutcome {
        let found = try await fetch(assets, in: library).filter { $0.value.canPerform(.delete) }
        let skipped = assets.filter { found[$0.id] == nil }
        guard !found.isEmpty else { return .deleted(skipped: skipped) }
        do {
            try await performDeletion(of: Array(found.values))
        } catch let error as PHPhotosError where error.code == .userCancelled {
            return .cancelled
        }
        return .deleted(skipped: skipped)
    }

    private static func performDeletion(of assets: [PHAsset]) async throws {
        nonisolated(unsafe) let assets = assets as NSArray
        // Photos calls the block on its own queue.
        try await PHPhotoLibrary.shared().performChanges { @Sendable in PHAssetChangeRequest.deleteAssets(assets) }
    }

    // MARK: - Downloading

    /// The full photo with the user's edits, downloaded if needed.
    static func imageData(for asset: Asset, in library: PhotosLibrary,
                          progress: @escaping @MainActor (Double) -> Void) async throws -> Data {
        guard let photo = try await fetch([asset], in: library)[asset.id] else { throw Failure.notAvailable }
        return try await request { request in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.version = .current
            options.progressHandler = { @Sendable value, _, _, _ in Task { @MainActor in progress(value) } }
            return PHImageManager.default().requestImageDataAndOrientation(for: photo, options: options) { @Sendable data, _, _, info in
                request.finish(data, info)
            }
        }
    }

    /// The full video with the user's edits, downloaded if needed.
    static func playerItem(for asset: Asset, in library: PhotosLibrary,
                           progress: @escaping @MainActor (Double) -> Void) async throws -> AVPlayerItem {
        guard let video = try await fetch([asset], in: library)[asset.id] else { throw Failure.notAvailable }
        return try await request { request in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.version = .current
            options.progressHandler = { @Sendable value, _, _, _ in Task { @MainActor in progress(value) } }
            return PHImageManager.default().requestPlayerItem(forVideo: video, options: options) { @Sendable item, info in
                request.finish(item, info)
            }
        }
    }

    /// The same as a file rather than for playing at once, which may only stream it.
    static func video(for asset: Asset, in library: PhotosLibrary,
                      progress: @escaping @MainActor (Double) -> Void) async throws -> AVAsset {
        guard let video = try await fetch([asset], in: library)[asset.id] else { throw Failure.notAvailable }
        return try await request { request in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.version = .current
            options.progressHandler = { @Sendable value, _, _, _ in Task { @MainActor in progress(value) } }
            return PHImageManager.default().requestAVAsset(forVideo: video, options: options) { @Sendable asset, _, info in
                request.finish(asset, info)
            }
        }
    }

    /// Waits for a PhotoKit request, and cancels it with the task.
    private static func request<Value>(_ start: (Request<Value>) -> PHImageRequestID) async throws -> Value {
        let request = Request<Value>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                request.begin(continuation)
                request.started(start(request))
            }.value
        } onCancel: {
            request.cancel()
        }
    }

    /// Hands over a result that PhotoKit made for this request alone.
    private struct Handover<Value>: @unchecked Sendable {
        let value: Value
    }

    /// PhotoKit may answer on any thread, before its request returns, or not at all once cancelled.
    private final class Request<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Handover<Value>, any Error>?
        private var id: PHImageRequestID?
        private var isCancelled = false

        func begin(_ continuation: CheckedContinuation<Handover<Value>, any Error>) {
            lock.withLock { self.continuation = continuation }
        }

        func started(_ id: PHImageRequestID) {
            let isCancelled = lock.withLock {
                self.id = id
                return self.isCancelled
            }
            if isCancelled { cancel() }
        }

        func cancel() {
            let id = lock.withLock {
                isCancelled = true
                return self.id
            }
            if let id { PHImageManager.default().cancelImageRequest(id) }
            take()?.resume(throwing: CancellationError())
        }

        func finish(_ value: Value?, _ info: [AnyHashable: Any]?) {
            guard let continuation = take() else { return }
            if let value {
                continuation.resume(returning: Handover(value: value))
            } else {
                continuation.resume(throwing: info?[PHImageErrorKey] as? any Error ?? Failure.notAvailable)
            }
        }

        /// At most one caller gets to answer.
        private func take() -> CheckedContinuation<Handover<Value>, any Error>? {
            lock.withLock {
                defer { continuation = nil }
                return continuation
            }
        }
    }
}
