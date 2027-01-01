import AVFoundation
import Photos
import PhotosLibraryKit
import UniformTypeIdentifiers

/// What needs Photos itself, through PhotoKit: deleting and reverting items, and downloading them from iCloud.
/// Going through Photos keeps the library and iCloud in step.
enum SystemPhotos {
    enum Failure: LocalizedError {
        case notSystemLibrary, accessDenied, notAvailable, hiddenNotAvailable, noEditedFile, noOriginal

        var errorDescription: String? {
            switch self {
            case .notSystemLibrary: "macOS only lets apps change or download items in the System Photo Library, and this library isn’t the one."
            case .accessDenied: "In System Settings, give Photos Library Tools full access under Privacy & Security > Photos, then try again."
            case .notAvailable: "Photos doesn’t make this item available to other apps."
            case .hiddenNotAvailable: "Photos doesn’t make hidden items available to other apps while the Hidden album is locked. In the settings of Photos, stop requiring Touch ID or a password for it, then try again."
            case .noEditedFile: "Photos has no finished edited file for this item."
            case .noOriginal: "Photos has no complete original for this item."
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

    // MARK: - Reverting

    enum RevertOutcome {
        case cancelled
        /// `skipped` are the ones Photos doesn't let this app change, or that still have edits.
        case reverted(skipped: [Asset])
    }

    /// Removes all edits and the finished edited files. Photos can't undo this. It also works on items for
    /// which Photos itself has no Revert button, such as videos with only the Cinematic effect switched off.
    static func revert(_ assets: [Asset], in library: PhotosLibrary) async throws -> RevertOutcome {
        let found = try await fetch(assets, in: library).filter { $0.value.canPerform(.content) }
        guard !found.isEmpty else { return .reverted(skipped: assets) }
        do {
            try await performRevert(of: Array(found.values))
        } catch let error as PHPhotosError where error.code == .userCancelled {
            return .cancelled
        }
        let after = try await fetch(assets, in: library)
        return .reverted(skipped: assets.filter { found[$0.id] == nil || after[$0.id]?.hasAdjustments != false })
    }

    private static func performRevert(of assets: [PHAsset]) async throws {
        // Photos calls the block on its own queue.
        try await PHPhotoLibrary.shared().performChanges { @Sendable in
            for asset in assets { PHAssetChangeRequest(for: asset).revertAssetContentToOriginal() }
        }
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

    // MARK: - Saving files

    enum FileVersion {
        /// As taken or imported, before any edits.
        case original
        /// The finished version with the edits.
        case edited

        var name: String { self == .original ? "original" : "edited version" }

        fileprivate func types(isVideo: Bool) -> [PHAssetResourceType] {
            switch self {
            case .original: isVideo ? [.video] : [.photo, .alternatePhoto, .pairedVideo]
            case .edited: isVideo ? [.fullSizeVideo] : [.fullSizePhoto, .fullSizePairedVideo]
            }
        }
    }

    enum SaveProgress {
        case downloading(Double)
        /// Bytes written so far.
        case writing(Int64)
    }

    /// Saves one version of an item, byte for byte as Photos has it, and downloads it if needed. A Live Photo has
    /// two files, and so does a RAW photo with a JPEG. Leaves nothing behind if it fails or is cancelled.
    static func saveFiles(_ version: FileVersion, of asset: Asset, in library: PhotosLibrary, to folder: URL,
                                progress: @escaping @MainActor (SaveProgress) -> Void) async throws -> [URL] {
        var resources: [PHAssetResource] = []
        var copies: [URL] = []
        do {
            guard let item = try await fetch([asset], in: library)[asset.id] else {
                throw asset.isHidden ? Failure.hiddenNotAvailable : .notAvailable
            }
            let types = version.types(isVideo: asset.kind.isVideo)
            let all = PHAssetResource.assetResources(for: item)
            resources = types.compactMap { type in all.first { $0.type == type } }
            // Without the main one, the rest isn't the whole item.
            guard resources.first?.type == types[0] else { throw version == .original ? Failure.noOriginal : .noEditedFile }
        } catch {
            // Photos doesn't share every item, for example deleted ones. Originals on this Mac don't need it.
            guard version == .original, let local = library.originalURLs(for: asset) else { throw error }
            (resources, copies) = ([], local)
        }

        // In the same folder, so that the finished files only need a new name.
        let unfinished = folder.appending(path: ".Unfinished \(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: unfinished, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: unfinished) }
        var files: [URL] = []
        var written: Int64 = 0
        for (index, resource) in resources.enumerated() {
            let type = UTType(resource.uniformTypeIdentifier)?.preferredFilenameExtension
            let named = (resource.originalFilename as NSString).pathExtension
            let file = unfinished.appending(path: "\(index).\(named.isEmpty ? type ?? "data" : named)")
            written += try await write(resource, to: file, after: written, progress: progress)
            files.append(file)
        }
        for (index, copy) in copies.enumerated() {
            let file = unfinished.appending(path: "\(index).\(copy.pathExtension)")
            try FileManager.default.copyItem(at: copy, to: file)
            files.append(file)
        }
        try Task.checkCancellation()
        return try PhotosLibrary.move(files, to: folder, naming: asset)
    }

    /// Returns the number of bytes. Photos can also write the file itself, but then it can't be cancelled.
    private static func write(_ resource: PHAssetResource, to file: URL, after before: Int64,
                              progress: @escaping @MainActor (SaveProgress) -> Void) async throws -> Int64 {
        let writer = try FileWriter(file)
        defer { writer.close() }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        options.progressHandler = { @Sendable value in Task { @MainActor in progress(.downloading(value)) } }
        let manager = PHAssetResourceManager.default()
        let _: Bool = try await request(cancel: { manager.cancelDataRequest($0) }) { request in
            manager.requestData(for: resource, options: options) { @Sendable data in
                do {
                    let count = try writer.write(data)
                    Task { @MainActor in progress(.writing(before + count)) }
                } catch {
                    request.cancel(throwing: error)
                }
            } completionHandler: { @Sendable error in
                request.finish(error == nil ? true : nil, error.map { [PHImageErrorKey: $0] })
            }
        }
        let count = try writer.finish()
        guard count > 0 else { throw Failure.notAvailable }
        return count
    }

    /// PhotoKit hands over data on its own queue, and may still do so after a request was cancelled.
    private final class FileWriter: @unchecked Sendable {
        private let lock = NSLock()
        private var handle: FileHandle?
        private var count: Int64 = 0

        init(_ file: URL) throws {
            try Data().write(to: file, options: .withoutOverwriting)
            handle = try FileHandle(forWritingTo: file)
        }

        /// Returns the number of bytes so far.
        func write(_ data: Data) throws -> Int64 {
            try lock.withLock {
                guard let handle else { throw CancellationError() }
                try handle.write(contentsOf: data)
                count += Int64(data.count)
                return count
            }
        }

        func finish() throws -> Int64 {
            try lock.withLock {
                try handle?.synchronize()
                try handle?.close()
                handle = nil
                return count
            }
        }

        func close() {
            lock.withLock {
                try? handle?.close()
                handle = nil
            }
        }
    }

    // MARK: - Requests

    /// Waits for a PhotoKit request, and cancels it with the task.
    private static func request<Value>(
        cancel: @escaping @Sendable (Int32) -> Void = { PHImageManager.default().cancelImageRequest($0) },
        _ start: (Request<Value>) -> Int32
    ) async throws -> Value {
        let request = Request<Value>(cancel: cancel)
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
        private var id: Int32?
        private var isCancelled = false
        private let cancelRequest: @Sendable (Int32) -> Void

        init(cancel: @escaping @Sendable (Int32) -> Void) { cancelRequest = cancel }

        func begin(_ continuation: CheckedContinuation<Handover<Value>, any Error>) {
            lock.withLock { self.continuation = continuation }
        }

        func started(_ id: Int32) {
            let isCancelled = lock.withLock {
                self.id = id
                return self.isCancelled
            }
            if isCancelled { cancel() }
        }

        func cancel(throwing error: any Error = CancellationError()) {
            let id = lock.withLock {
                isCancelled = true
                return self.id
            }
            if let id { cancelRequest(id) }
            take()?.resume(throwing: error)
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
