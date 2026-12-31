import Foundation
import ImageIO

/// A `.photoslibrary` package on disk. Nothing here writes to it.
public struct PhotosLibrary: Sendable, Equatable {
    public enum OpenError: Error, LocalizedError, Equatable {
        case notALibrary
        case accessDenied

        public var errorDescription: String? {
            switch self {
            case .notALibrary: "This isn’t a Photos library, or it has no database."
            case .accessDenied: "macOS didn’t allow access to this Photos library."
            }
        }
    }

    public let url: URL

    public init(url: URL) { self.url = url }

    public static var defaultURL: URL {
        URL.homeDirectory.appending(path: "Pictures/Photos Library.photoslibrary", directoryHint: .isDirectory)
    }

    var databaseURL: URL { url.appending(path: "database/Photos.sqlite") }

    /// SQLite reports a privacy denial as a generic "unable to open", so tell the cases apart first.
    func checkAccess() throws {
        do {
            let files = try FileManager.default.contentsOfDirectory(
                atPath: url.appending(path: "database").path(percentEncoded: false))
            guard files.contains("Photos.sqlite") else { throw OpenError.notALibrary }
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw OpenError.accessDenied
        } catch is CocoaError {
            throw OpenError.notALibrary
        }
    }

    // MARK: - Files

    private func scopeURL(_ source: Asset.Source) -> URL {
        switch source {
        case .personalLibrary, .sharedLibrary: url
        case .sharedAlbum: url.appending(path: "scopes/cloudsharing")
        case .sharedWithYou: url.appending(path: "scopes/syndication")
        }
    }

    func originalsFolder(_ source: Asset.Source) -> URL {
        scopeURL(source).appending(path: source == .sharedAlbum ? "data" : "originals", directoryHint: .notDirectory)
    }

    /// Small image Photos keeps for every asset, even when the original is only in iCloud.
    public func thumbnailURL(for asset: Asset) -> URL {
        derivative("masters", "_4_5005_c.jpeg", asset)
    }

    /// Local images for a larger preview, best first. Photos' own previews come before the
    /// original because they include the user's edits.
    public func previewURLs(for asset: Asset) -> [URL] {
        var urls = [derivative(nil, "_1_102_o.jpeg", asset), derivative(nil, "_1_105_c.jpeg", asset)]
        if !asset.kind.isVideo, let original = asset.originalURL { urls.append(original) }
        urls.append(thumbnailURL(for: asset))
        return urls
    }

    /// The best local file to show in Quick Look: with the user's edits, and playable for a video.
    /// Falls back to a smaller picture when the original is only in iCloud.
    public func quickLookURL(for asset: Asset) -> URL? {
        Self.firstExisting(mediaURLs(for: asset) + previewURLs(for: asset))
    }

    /// Local pictures with the most detail, best first, with the user's edits. For a video, its poster.
    public func fullSizeURLs(for asset: Asset) -> [URL] {
        (asset.kind.isVideo ? [] : mediaURLs(for: asset)) + previewURLs(for: asset)
    }

    /// The local file to play for a video, with the user's edits if they are on this Mac.
    public func videoURL(for asset: Asset) -> URL? {
        asset.kind.isVideo ? Self.firstExisting(mediaURLs(for: asset)) : nil
    }

    /// Where the full photo or video would be, best first.
    private func mediaURLs(for asset: Asset) -> [URL] {
        var urls: [URL] = []
        if asset.isEdited {
            let suffixes = asset.kind.isVideo ? ["_2_0_a.mov"] : ["_1_201_a.heic", "_1_201_a.jpeg"]
            urls += suffixes.map { renderURL($0, asset.id, asset.source) }
        }
        // An edited photo's original lacks the edits, so there Photos' own previews come first.
        if let original = asset.originalURL, asset.kind.isVideo || !asset.isEdited { urls.append(original) }
        return urls
    }

    private static func firstExisting(_ urls: [URL]) -> URL? {
        urls.first { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    func editsURL(for asset: Asset) -> URL { editsURL(id: asset.id, source: asset.source) }

    func editsURL(id: Asset.ID, source: Asset.Source) -> URL { renderURL(".plist", id, source) }

    private func renderURL(_ suffix: String, _ id: Asset.ID, _ source: Asset.Source) -> URL {
        scopeURL(source).appending(path: "resources/renders").appending(path: String(id.prefix(1)))
            .appending(path: id + suffix)
    }

    /// Decodes the first of these images that exists, scaled down to fit.
    public static func decodeImage(_ urls: [URL], maxPixels: Int) -> CGImage? {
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
    }

    private func derivative(_ folder: String?, _ suffix: String, _ asset: Asset) -> URL {
        var base = scopeURL(asset.source).appending(path: "resources/derivatives")
        if let folder { base.append(path: folder) }
        return base.appending(path: String(asset.id.prefix(1))).appending(path: asset.id + suffix)
    }
}
