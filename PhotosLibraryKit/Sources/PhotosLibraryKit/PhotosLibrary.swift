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
        if !asset.kind.isVideo, let original = asset.expectedOriginalURL { urls.append(original) }
        urls.append(thumbnailURL(for: asset))
        return urls
    }

    /// The full photo or video, with the user's edits, if it is on this Mac rather than only in iCloud.
    public func fullURL(for asset: Asset) -> URL? {
        mediaURLs(for: asset).first { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    /// The still picture shown for an item whose full version isn't on this Mac.
    public func previewURL(for asset: Asset) -> URL? {
        previewURLs(for: asset).first { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    /// Copies the full photos and videos out of the library, with the names they had when they were added.
    /// Never replaces a file: a name that is taken gets a number. Skips items that aren't on this Mac.
    public func copyFiles(of assets: [Asset], to folder: URL) throws -> [URL] {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        return try assets.compactMap { asset in
            guard let source = fullURL(for: asset) else { return nil }
            let name = (asset.filename as NSString).deletingPathExtension
            // An edited photo can have another format than its original.
            let type = source.pathExtension
            let original = (asset.filename as NSString).pathExtension
            let suffix = original.lowercased() == type.lowercased() ? original : type
            var number = 1
            while true {
                let target = folder.appending(path: (number == 1 ? name : "\(name) \(number)") + ".\(suffix)")
                do {
                    try files.copyItem(at: source, to: target)
                    return target
                } catch CocoaError.fileWriteFileExists {
                    number += 1
                }
            }
        }
    }

    /// Moves files that belong to one item into a folder, all with the item's name and their own extension.
    /// Never replaces a file: if a name is taken, all get the same number.
    public static func move(_ files: [URL], to folder: URL, naming asset: Asset) throws -> [URL] {
        let name = (asset.filename as NSString).deletingPathExtension
        let original = (asset.filename as NSString).pathExtension
        var number = 1
        while true {
            var moved: [(from: URL, to: URL)] = []
            do {
                for (index, file) in files.enumerated() {
                    // Two of the same type can't have the same name.
                    let same = files[..<index].count { $0.pathExtension.lowercased() == file.pathExtension.lowercased() }
                    let type = original.lowercased() == file.pathExtension.lowercased() ? original : file.pathExtension
                    let target = folder.appending(path: (number == 1 ? name : "\(name) \(number)") + (same > 0 ? "-\(same + 1)" : "") + ".\(type)")
                    try FileManager.default.moveItem(at: file, to: target)
                    moved.append((file, target))
                }
                return moved.map(\.to)
            } catch {
                for (from, to) in moved { try FileManager.default.moveItem(at: to, to: from) }
                guard case CocoaError.fileWriteFileExists = error else { throw error }
                number += 1
            }
        }
    }

    /// The original of an item, and the video of a Live Photo. Nil unless all of it is on this Mac.
    public func originalURLs(for asset: Asset) -> [URL]? {
        guard let original = asset.expectedOriginalURL, Asset.isHere(original.path(percentEncoded: false)) else { return nil }
        guard asset.kind == .livePhoto else { return [original] }
        let video = original.deletingLastPathComponent().appending(path: asset.id + "_3.mov")
        return Asset.isHere(video.path(percentEncoded: false)) ? [original, video] : nil
    }

    /// The finished version of an edited item, if it is on this Mac rather than only in iCloud.
    public func editedURL(for asset: Asset) -> URL? {
        editedURLs(for: asset).first { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    /// Local pictures with the most detail, best first, with the user's edits. For a video, its poster.
    public func fullSizeURLs(for asset: Asset) -> [URL] {
        (asset.kind.isVideo ? [] : mediaURLs(for: asset)) + previewURLs(for: asset)
    }

    /// Where the full photo or video would be, best first.
    private func mediaURLs(for asset: Asset) -> [URL] {
        var urls = editedURLs(for: asset)
        // An edited photo's original lacks the edits, so without a finished version the full photo isn't here.
        if let original = asset.expectedOriginalURL, asset.kind.isVideo || !asset.isEdited { urls.append(original) }
        return urls
    }

    private func editedURLs(for asset: Asset) -> [URL] {
        guard asset.isEdited else { return [] }
        let suffixes = asset.kind.isVideo ? ["_2_0_a.mov"] : ["_1_201_a.heic", "_1_201_a.jpeg"]
        return suffixes.map { renderURL($0, asset.id, asset.source) }
    }

    func editsURL(for asset: Asset) -> URL { editsURL(id: asset.id, source: asset.source) }

    func editsURL(id: Asset.ID, source: Asset.Source) -> URL { renderURL(".plist", id, source) }

    private func renderURL(_ suffix: String, _ id: Asset.ID, _ source: Asset.Source) -> URL {
        scopeURL(source).appending(path: "resources/renders").appending(path: String(id.prefix(1)))
            .appending(path: id + suffix)
    }

    /// Decodes the first of these images that exists, scaled down to fit.
    public static func decodeImage(_ urls: [URL], maxPixels: Int) -> CGImage? {
        for url in urls {
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let image = decode(source, maxPixels: maxPixels) { return image }
        }
        return nil
    }

    public static func decodeImage(_ data: Data, maxPixels: Int) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { decode($0, maxPixels: maxPixels) }
    }

    private static func decode(_ source: CGImageSource, maxPixels: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    }

    private func derivative(_ folder: String?, _ suffix: String, _ asset: Asset) -> URL {
        var base = scopeURL(asset.source).appending(path: "resources/derivatives")
        if let folder { base.append(path: folder) }
        return base.appending(path: String(asset.id.prefix(1))).appending(path: asset.id + suffix)
    }
}
