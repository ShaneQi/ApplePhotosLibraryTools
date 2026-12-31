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

    /// Photos whose cached full picture was made from a smaller preview, as the full version wasn't here.
    private static var madeFromPreview: Set<NSString> = []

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

    /// Nil if the cached one lacks the detail of the full version.
    static func cachedFull(_ asset: Asset) -> NSImage? {
        madeFromPreview.contains(key(asset)) ? nil : cached(asset, .full)
    }

    static func image(_ asset: Asset, _ size: Size, in library: PhotosLibrary) async -> NSImage? {
        let isPreview = size == .full && !asset.kind.isVideo && library.fullURL(for: asset) == nil
        if let cached = size == .full && !isPreview ? cachedFull(asset) : cached(asset, size) { return cached }
        let urls = switch size {
        case .thumbnail: [library.thumbnailURL(for: asset)]
        case .tile, .largeTile: library.previewURLs(for: asset)
        case .full: library.fullSizeURLs(for: asset)
        }
        let maxPixels = size.maxPixels
        let decoded = await Task.detached(priority: .userInitiated) {
            PhotosLibrary.decodeImage(urls, maxPixels: maxPixels)
        }.value
        // A download may have brought the full version meanwhile.
        if isPreview, let full = cachedFull(asset) { return full }
        return decoded.map { store($0, asset, size, isPreview: isPreview) }
    }

    /// Gets the full photo from iCloud, through Photos.
    static func download(_ asset: Asset, in library: PhotosLibrary,
                         progress: @escaping @MainActor (Double) -> Void) async throws -> NSImage {
        if let cached = cachedFull(asset) { return cached }
        let data = try await SystemPhotos.imageData(for: asset, in: library, progress: progress)
        return try await keep(data, for: asset)
    }

    /// Caches a full photo that isn't in the library.
    @discardableResult
    static func keep(_ data: Data, for asset: Asset) async throws -> NSImage {
        let maxPixels = Size.full.maxPixels
        let decoded = await Task.detached(priority: .userInitiated) {
            PhotosLibrary.decodeImage(data, maxPixels: maxPixels)
        }.value
        guard let decoded else { throw SystemPhotos.Failure.notAvailable }
        return store(decoded, asset, .full)
    }

    private static func store(_ decoded: CGImage, _ asset: Asset, _ size: Size, isPreview: Bool = false) -> NSImage {
        if size == .full {
            if isPreview { madeFromPreview.insert(key(asset)) } else { madeFromPreview.remove(key(asset)) }
        }
        let image = NSImage(cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height))
        caches[size]?.setObject(image, forKey: key(asset), cost: decoded.bytesPerRow * decoded.height)
        return image
    }
}
