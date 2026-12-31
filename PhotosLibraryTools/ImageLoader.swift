import AppKit
import PhotosLibraryKit

/// Decodes images off the main thread. Only `download` uses the network.
@MainActor
enum ImageLoader {
    /// Smallest first.
    enum Size: CaseIterable {
        case thumbnail, tile, largeTile
        /// Enough to fill a window as large as the largest screen.
        case full

        /// The longest side.
        @MainActor var maxPixels: Int {
            switch self {
            case .thumbnail: 80
            case .tile: 480
            case .largeTile: 1_200
            case .full:
                NSScreen.screens.map { Int(max($0.frame.width, $0.frame.height) * $0.backingScaleFactor) }
                    .reduce(3_200, max)
            }
        }
    }

    private static let caches: [Size: NSCache<NSString, NSImage>] = {
        func cache(megabytes: Int) -> NSCache<NSString, NSImage> {
            let cache = NSCache<NSString, NSImage>()
            cache.totalCostLimit = megabytes << 20
            return cache
        }
        return [.thumbnail: cache(megabytes: 50), .tile: cache(megabytes: 200),
                .largeTile: cache(megabytes: 300), .full: cache(megabytes: 400)]
    }()

    /// Items whose cached full picture came from iCloud, rather than from a smaller local preview.
    private static var downloaded: Set<NSString> = []

    /// Includes the date, so that an item edited in Photos is decoded again after a reload.
    private static func key(_ asset: Asset) -> NSString {
        "\(asset.id) \(asset.dateModified?.timeIntervalSinceReferenceDate ?? 0)" as NSString
    }

    static func cached(_ asset: Asset, _ size: Size) -> NSImage? {
        caches[size]?.object(forKey: key(asset))
    }

    static func bestCached(_ asset: Asset) -> NSImage? {
        Size.allCases.reversed().lazy.compactMap { cached(asset, $0) }.first
    }

    static func cachedDownload(_ asset: Asset) -> NSImage? {
        downloaded.contains(key(asset)) ? cached(asset, .full) : nil
    }

    static func image(_ asset: Asset, _ size: Size, in library: PhotosLibrary) async -> NSImage? {
        if let cached = cached(asset, size) { return cached }
        let urls = switch size {
        case .thumbnail: [library.thumbnailURL(for: asset)]
        case .tile, .largeTile: library.previewURLs(for: asset)
        case .full: library.fullSizeURLs(for: asset)
        }
        let maxPixels = size.maxPixels
        let decoded = await Task.detached(priority: .userInitiated) {
            PhotosLibrary.decodeImage(urls, maxPixels: maxPixels)
        }.value
        return decoded.map { store($0, asset, size) }
    }

    /// Gets the full photo from iCloud, through Photos.
    static func download(_ asset: Asset, in library: PhotosLibrary,
                         progress: @escaping @MainActor (Double) -> Void) async throws -> NSImage {
        if let cached = cachedDownload(asset) { return cached }
        let data = try await SystemPhotos.imageData(for: asset, in: library, progress: progress)
        let maxPixels = Size.full.maxPixels
        let decoded = await Task.detached(priority: .userInitiated) {
            PhotosLibrary.decodeImage(data, maxPixels: maxPixels)
        }.value
        guard let decoded else { throw SystemPhotos.Failure.notAvailable }
        downloaded.insert(key(asset))
        return store(decoded, asset, .full)
    }

    private static func store(_ decoded: CGImage, _ asset: Asset, _ size: Size) -> NSImage {
        let image = NSImage(cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height))
        caches[size]?.setObject(image, forKey: key(asset), cost: decoded.bytesPerRow * decoded.height)
        return image
    }
}
