import AppKit
import ImageIO
import PhotosLibraryKit

/// Decodes local images off the main thread. Never downloads anything.
enum ImageLoader {
    @MainActor private static let thumbnails: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 2_000
        return cache
    }()

    @MainActor static func cachedThumbnail(_ asset: Asset) -> NSImage? {
        thumbnails.object(forKey: asset.id as NSString)
    }

    @MainActor static func thumbnail(_ asset: Asset, in library: PhotosLibrary) async -> NSImage? {
        if let cached = cachedThumbnail(asset) { return cached }
        let image = await load([library.thumbnailURL(for: asset)], maxPixels: 80)
        if let image { thumbnails.setObject(image, forKey: asset.id as NSString) }
        return image
    }

    static func preview(_ asset: Asset, in library: PhotosLibrary) async -> NSImage? {
        await load(library.previewURLs(for: asset), maxPixels: 1_200)
    }

    private static func load(_ urls: [URL], maxPixels: Int) async -> NSImage? {
        let decoded = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            let options = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ] as CFDictionary
            for url in urls {
                if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                   let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) { return image }
            }
            return nil
        }.value
        return decoded.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
    }
}
