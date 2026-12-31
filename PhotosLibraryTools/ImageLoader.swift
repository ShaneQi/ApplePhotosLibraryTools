import AppKit
import PhotosLibraryKit

/// Decodes local images off the main thread. Never downloads anything.
@MainActor
enum ImageLoader {
    /// The longest side in pixels. Smallest first.
    enum Size: Int, CaseIterable {
        case thumbnail = 80
        case tile = 480
        case largeTile = 1_200
        /// Enough for a window as large as the screen.
        case full = 3_200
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

    static func cached(_ asset: Asset, _ size: Size) -> NSImage? {
        caches[size]?.object(forKey: asset.id as NSString)
    }

    static func bestCached(_ asset: Asset) -> NSImage? {
        Size.allCases.reversed().lazy.compactMap { cached(asset, $0) }.first
    }

    static func image(_ asset: Asset, _ size: Size, in library: PhotosLibrary) async -> NSImage? {
        if let cached = cached(asset, size) { return cached }
        let urls = switch size {
        case .thumbnail: [library.thumbnailURL(for: asset)]
        case .tile, .largeTile: library.previewURLs(for: asset)
        case .full: library.fullSizeURLs(for: asset)
        }
        let decoded = await Task.detached(priority: .userInitiated) {
            PhotosLibrary.decodeImage(urls, maxPixels: size.rawValue)
        }.value
        guard let decoded else { return nil }
        let image = NSImage(cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height))
        caches[size]?.setObject(image, forKey: asset.id as NSString, cost: decoded.bytesPerRow * decoded.height)
        return image
    }
}
