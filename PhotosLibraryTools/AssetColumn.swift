import Foundation
import PhotosLibraryKit
import UniformTypeIdentifiers

enum AssetColumn: String, CaseIterable, Sendable {
    case filename, dateTaken, kind, types, size, dimensions, duration, favorite, source, albums, people, keywords
    case title, camera, format, onThisMac, status, dateAdded, dateModified

    var label: String {
        switch self {
        case .filename: "Filename"
        case .dateTaken: "Date Taken"
        case .kind: "Kind"
        case .types: "Types"
        case .size: "Size"
        case .dimensions: "Dimensions"
        case .duration: "Duration"
        case .favorite: "Favorite"
        case .source: "Source"
        case .albums: "Albums"
        case .people: "People"
        case .keywords: "Keywords"
        case .title: "Title"
        case .camera: "Camera"
        case .format: "Format"
        case .onThisMac: "Original"
        case .status: "Status"
        case .dateAdded: "Date Added"
        case .dateModified: "Date Modified"
        }
    }

    var width: CGFloat {
        switch self {
        case .filename: 200
        case .dateTaken, .dateAdded, .dateModified: 185
        case .albums, .camera, .types: 160
        case .size, .duration, .favorite: 70
        default: 110
        }
    }

    var isHiddenByDefault: Bool {
        switch self {
        case .title, .format, .dateAdded, .dateModified, .keywords: true
        default: false
        }
    }

    var isNumeric: Bool { self == .size || self == .dimensions || self == .duration }

    /// Largest, newest and favorites first is the more useful first click for these.
    var sortsAscendingFirst: Bool {
        switch self {
        case .size, .dimensions, .duration, .favorite, .dateTaken, .dateAdded, .dateModified: false
        default: true
        }
    }

    func sortKey(_ asset: Asset) -> SortKey {
        switch self {
        case .dateTaken: .number(asset.dateTaken?.timeIntervalSinceReferenceDate)
        case .dateAdded: .number(asset.dateAdded?.timeIntervalSinceReferenceDate)
        case .dateModified: .number(asset.dateModified?.timeIntervalSinceReferenceDate)
        case .size: .number(asset.fileSize.map(Double.init))
        case .dimensions: .number(Double(asset.pixelCount))
        case .duration: .number(asset.duration)
        case .favorite: .number(asset.isFavorite ? 1 : 0)
        default: .text(text(asset).isEmpty ? nil : text(asset))
        }
    }

    func text(_ asset: Asset) -> String {
        switch self {
        case .filename: asset.filename
        case .dateTaken: asset.dateTaken?.formatted(Self.date) ?? ""
        case .dateAdded: asset.dateAdded?.formatted(Self.date) ?? ""
        case .dateModified: asset.dateModified?.formatted(Self.date) ?? ""
        case .kind: asset.kind.rawValue
        case .types: asset.types.map(\.rawValue).joined(separator: ", ")
        case .size: asset.fileSize.map { Int64($0).formatted(.byteCount(style: .file)) } ?? ""
        case .dimensions: asset.dimensionsText
        case .duration: asset.durationText ?? ""
        case .favorite: asset.isFavorite ? "♥" : ""
        case .source: asset.source.rawValue
        case .albums: asset.albums.joined(separator: ", ")
        case .people: asset.people.joined(separator: ", ")
        case .keywords: asset.keywords.joined(separator: ", ")
        case .title: asset.title ?? ""
        case .camera: asset.camera.name ?? ""
        case .format: asset.formatText
        case .onThisMac: asset.originalURL == nil ? "Not on this Mac" : "On this Mac"
        case .status: asset.statusText
        }
    }

    private static let date = Date.FormatStyle(date: .abbreviated, time: .shortened)
}

extension Asset {
    var dimensionsText: String { width > 0 && height > 0 ? "\(width) × \(height)" : "" }

    var durationText: String? {
        duration.map {
            let seconds = Duration.seconds($0.rounded())
            return seconds.formatted(.time(pattern: $0 >= 3600 ? .hourMinuteSecond : .minuteSecond))
        }
    }

    var formatText: String {
        guard let typeIdentifier else { return "" }
        return UTType(typeIdentifier)?.preferredFilenameExtension?.uppercased() ?? typeIdentifier
    }

    var statusText: String {
        var parts: [String] = []
        if isTrashed { parts.append("Deleted") }
        if isHidden { parts.append("Hidden") }
        if isEdited { parts.append("Edited") }
        return parts.joined(separator: ", ")
    }
}
