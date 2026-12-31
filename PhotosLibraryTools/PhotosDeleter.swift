import Photos
import PhotosLibraryKit

/// Moves items to Recently Deleted through PhotoKit, so Photos and iCloud stay in step. macOS asks the
/// user to confirm every time.
enum PhotosDeleter {
    enum Failure: LocalizedError {
        case notSystemLibrary, accessDenied

        var errorDescription: String? {
            switch self {
            case .notSystemLibrary:
                "macOS only lets apps delete from the System Photo Library, and this library isn’t the one. Nothing was deleted."
            case .accessDenied:
                "In System Settings, give Photos Library Tools full access under Privacy & Security > Photos, then try again. Nothing was deleted."
            }
        }
    }

    enum Outcome {
        case cancelled
        /// `skipped` are the ones Photos doesn't let this app delete.
        case deleted(skipped: [Asset])
    }

    /// PhotoKit always works on the system library, whatever library the app has open. A copy of that
    /// library has the same identifiers, so without this check a review of the copy would delete from
    /// the real one. There is no public way to ask, and if this one goes away the answer is no.
    static func canDelete(from library: PhotosLibrary) -> Bool {
        let selector = NSSelectorFromString("systemPhotoLibraryURL")
        guard PHPhotoLibrary.responds(to: selector),
              let system = PHPhotoLibrary.perform(selector)?.takeUnretainedValue() as? URL else { return false }
        func path(_ url: URL) -> String {
            url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
                .trimmingCharacters(in: ["/"])
        }
        return path(system) == path(library.url)
    }

    static func delete(_ assets: [Asset], from library: PhotosLibrary) async throws -> Outcome {
        guard canDelete(from: library) else { throw Failure.notSystemLibrary }
        guard await PHPhotoLibrary.requestAuthorization(for: .readWrite) == .authorized else {
            throw Failure.accessDenied
        }

        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        options.includeAllBurstAssets = true
        let identifiers = assets.map { "\($0.id)/L0/001" }
        var found: [PHAsset] = []
        PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: options).enumerateObjects { asset, _, _ in
            if asset.canPerform(.delete) { found.append(asset) }
        }
        let foundIDs = Set(found.map(\.localIdentifier))
        let skipped = zip(assets, identifiers).filter { !foundIDs.contains($0.1) }.map(\.0)
        guard !found.isEmpty else { return .deleted(skipped: skipped) }

        do {
            try await performDeletion(of: found)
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
}
