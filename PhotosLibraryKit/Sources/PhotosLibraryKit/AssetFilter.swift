import Foundation

public enum AssetFilter: String, CaseIterable, Identifiable, Sendable {
    case library = "Library"
    case personalLibrary = "Personal Library"
    case sharedLibrary = "Shared Library"
    case everything = "Everything"
    case sharedAlbums = "Shared Albums"
    case sharedWithYou = "Shared with You"
    case hidden = "Hidden"
    case recentlyDeleted = "Recently Deleted"

    public var id: Self { self }

    public func includes(_ asset: Asset) -> Bool {
        switch self {
        case .everything: true
        case .library: asset.source.isLibrary && !asset.isHidden && !asset.isTrashed
        case .personalLibrary: asset.source == .personalLibrary && !asset.isHidden && !asset.isTrashed
        case .sharedLibrary: asset.source == .sharedLibrary && !asset.isHidden && !asset.isTrashed
        case .sharedAlbums: asset.source == .sharedAlbum
        case .sharedWithYou: asset.source == .sharedWithYou
        case .hidden: asset.isHidden
        case .recentlyDeleted: asset.isTrashed
        }
    }
}

extension Asset {
    /// Every word must appear somewhere in the asset's text.
    public func matches(_ search: String) -> Bool {
        search.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            filename.localizedStandardContains(word)
                || title?.localizedStandardContains(word) == true
                || caption?.localizedStandardContains(word) == true
                || camera.name?.localizedStandardContains(word) == true
                || kind.rawValue.localizedStandardContains(word)
                || types.contains { $0.rawValue.localizedStandardContains(word) }
                || (albums + keywords + people).contains { $0.localizedStandardContains(word) }
        }
    }
}
