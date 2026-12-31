import Foundation

/// One photo or video. Immutable, and a class so that large lists are cheap to sort and filter.
public final class Asset: Identifiable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case photo = "Photo"
        case livePhoto = "Live Photo"
        case panorama = "Panorama"
        case screenshot = "Screenshot"
        case video = "Video"
        case sloMo = "Slo-mo"
        case timeLapse = "Time-lapse"
        case screenRecording = "Screen Recording"
        case other = "Other"

        public var isVideo: Bool {
            switch self {
            case .video, .sloMo, .timeLapse, .screenRecording: true
            default: false
            }
        }

        init(kind: Int, subtype: Int, isScreenshot: Bool) {
            switch (kind, subtype) {
            case (0, 1): self = .panorama
            case (0, 2): self = .livePhoto
            case (0, 10): self = .screenshot
            case (0, _): self = isScreenshot ? .screenshot : .photo
            case (1, 101): self = .sloMo
            case (1, 102): self = .timeLapse
            case (1, 103): self = .screenRecording
            case (1, _): self = .video
            default: self = .other
            }
        }
    }

    /// Everything special about how the asset was taken. One asset can have several.
    public enum MediaType: String, Sendable, CaseIterable {
        case livePhoto = "Live Photo"
        case panorama = "Panorama"
        case screenshot = "Screenshot"
        case sloMo = "Slo-mo"
        case timeLapse = "Time-lapse"
        case screenRecording = "Screen Recording"
        /// The background blur is on.
        case portrait = "Portrait"
        case cinematic = "Cinematic"
        case spatial = "Spatial"
        case loop = "Loop"
        case bounce = "Bounce"
        case longExposure = "Long Exposure"
        case selfie = "Selfie"
        case burst = "Burst"
        case animated = "Animated"
        case raw = "RAW"
        case hdr = "HDR"
        /// Depth was recorded without the Portrait blur being on. Recent iPhones do this on their own.
        case depth = "Has Depth"

        init?(_ kind: Kind) {
            switch kind {
            case .photo, .video, .other: return nil
            default: self.init(rawValue: kind.rawValue)
            }
        }
    }

    /// Where in Photos the asset belongs.
    public enum Source: String, Sendable, CaseIterable {
        case personalLibrary = "Personal Library"
        /// The iCloud Shared Library, which is separate from shared albums.
        case sharedLibrary = "Shared Library"
        case sharedAlbum = "Shared Album"
        case sharedWithYou = "Shared with You"

        init(bundleScope: Int, isInSharedLibrary: Bool) {
            switch bundleScope {
            case 1, 2: self = .sharedAlbum
            case 3: self = .sharedWithYou
            default: self = isInSharedLibrary ? .sharedLibrary : .personalLibrary
            }
        }

        /// Whether it is part of the user's own library, personal or shared.
        public var isLibrary: Bool { self == .personalLibrary || self == .sharedLibrary }
    }

    public struct Coordinate: Sendable, Equatable {
        public let latitude: Double
        public let longitude: Double
    }

    /// The original file's size and EXIF orientation, before any edits.
    public struct Original: Sendable, Equatable {
        public let width: Int
        public let height: Int
        public let orientation: Int
    }

    public struct Camera: Sendable, Equatable {
        public var make: String?
        public var model: String?
        public var lens: String?
        public var iso: Int?
        public var aperture: Double?
        public var shutterSpeed: Double?
        public var focalLength: Double?
        public var focalLength35mm: Int?

        public var isEmpty: Bool { self == Camera() }

        /// "Apple iPhone 15", without repeating a make the model already includes.
        public var name: String? {
            guard let model else { return make }
            guard let make, !model.localizedCaseInsensitiveContains(make) else { return model }
            return "\(make) \(model)"
        }
    }

    public let id: String
    public let filename: String
    public let kind: Kind
    /// In the order of `MediaType`.
    public let types: [MediaType]
    public let source: Source
    public let title: String?
    public let caption: String?
    public let dateTaken: Date?
    public let dateAdded: Date?
    public let dateModified: Date?
    public let dateTrashed: Date?
    /// Seconds from GMT where the asset was taken.
    public let timeZoneOffset: Int?
    public let width: Int
    public let height: Int
    public let duration: Double?
    public let fileSize: Int?
    public let typeIdentifier: String?
    public let isFavorite: Bool
    public let isHidden: Bool
    public let isTrashed: Bool
    public let isEdited: Bool
    /// The camera saved the edits itself, as for Portrait photos and slo-mo, and nobody changed them since.
    public let isEditedByCamera: Bool
    public let original: Original?
    public let isBurst: Bool
    public let coordinate: Coordinate?
    public let camera: Camera
    public let albums: [String]
    public let keywords: [String]
    public let people: [String]
    let originalPath: String?
    /// Whether the original was on this Mac, rather than only in iCloud, when last checked.
    let hasOriginal: Bool

    init(
        id: String, filename: String, kind: Kind, types: [MediaType], source: Source, title: String?, caption: String?,
        dateTaken: Date?, dateAdded: Date?, dateModified: Date?, dateTrashed: Date?, timeZoneOffset: Int?,
        width: Int, height: Int, duration: Double?, fileSize: Int?, typeIdentifier: String?,
        isFavorite: Bool, isHidden: Bool, isTrashed: Bool, isEdited: Bool, isEditedByCamera: Bool, original: Original?,
        isBurst: Bool, coordinate: Coordinate?, camera: Camera, albums: [String], keywords: [String], people: [String],
        originalPath: String?, hasOriginal: Bool
    ) {
        self.id = id
        self.filename = filename
        self.kind = kind
        self.types = types
        self.source = source
        self.title = title
        self.caption = caption
        self.dateTaken = dateTaken
        self.dateAdded = dateAdded
        self.dateModified = dateModified
        self.dateTrashed = dateTrashed
        self.timeZoneOffset = timeZoneOffset
        self.width = width
        self.height = height
        self.duration = duration
        self.fileSize = fileSize
        self.typeIdentifier = typeIdentifier
        self.isFavorite = isFavorite
        self.isHidden = isHidden
        self.isTrashed = isTrashed
        self.isEdited = isEdited
        self.isEditedByCamera = isEditedByCamera
        self.original = original
        self.isBurst = isBurst
        self.coordinate = coordinate
        self.camera = camera
        self.albums = albums
        self.keywords = keywords
        self.people = people
        self.originalPath = originalPath
        self.hasOriginal = hasOriginal
    }

    /// The original file, when it is on this Mac rather than only in iCloud.
    public var originalURL: URL? {
        hasOriginal ? expectedOriginalURL : nil
    }

    /// Where the original is, or would be once downloaded.
    var expectedOriginalURL: URL? { originalPath.map { URL(filePath: $0, directoryHint: .notDirectory) } }

    static func isHere(_ path: String?) -> Bool { path.map { access($0, F_OK) == 0 } ?? false }

    /// Looks for the original again. Returns a new version of the asset if it was downloaded or removed since.
    public func recheckingOriginal() -> Asset? {
        let isHere = Self.isHere(originalPath)
        guard isHere != hasOriginal else { return nil }
        return Asset(
            id: id, filename: filename, kind: kind, types: types, source: source, title: title, caption:
            caption, dateTaken: dateTaken, dateAdded: dateAdded, dateModified: dateModified, dateTrashed:
            dateTrashed, timeZoneOffset: timeZoneOffset, width: width, height: height, duration: duration,
            fileSize: fileSize, typeIdentifier: typeIdentifier, isFavorite: isFavorite, isHidden: isHidden,
            isTrashed: isTrashed, isEdited: isEdited, isEditedByCamera: isEditedByCamera, original:
            original, isBurst: isBurst, coordinate: coordinate, camera: camera, albums: albums, keywords:
            keywords, people: people, originalPath: originalPath,
            hasOriginal: isHere)
    }

    public var pixelCount: Int { width * height }

    /// Opens the item in the Photos app. Photos uses this form itself, but Apple doesn't document it.
    public var photosAppURL: URL { URL(string: "photos://asset?identifier=\(id)/L0/001")! }
}
