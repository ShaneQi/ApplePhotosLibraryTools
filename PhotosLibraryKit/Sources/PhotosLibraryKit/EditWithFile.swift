import Foundation

/// A file that Photos made for an app chosen under Edit With. Photos puts each in a folder named after the
/// item, inside the library: `private/com.apple.Photos/ExternalEditSessions/<identifier>/IMG_1234.jpeg`.
/// Apple doesn't document this.
public struct EditWithFile: Equatable, Sendable {
    public let libraryURL: URL
    public let assetID: Asset.ID

    /// Nil for any other file.
    public init?(_ file: URL) {
        let parts = file.standardizedFileURL.pathComponents
        guard file.isFileURL, parts.count > 6, parts.dropLast(2).suffix(3) == ["private", "com.apple.Photos", "ExternalEditSessions"],
              let id = UUID(uuidString: parts[parts.count - 2]) else { return nil }
        assetID = id.uuidString
        libraryURL = (0..<5).reduce(file.standardizedFileURL) { url, _ in url.deletingLastPathComponent() }
    }
}
