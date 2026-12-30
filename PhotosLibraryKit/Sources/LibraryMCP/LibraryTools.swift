import Foundation
import ImageIO
import PhotosLibraryKit
import UniformTypeIdentifiers

/// The tools themselves. All of them only read.
struct LibraryTools {
    private let library: PhotosLibrary
    private let assets: [Asset]
    private let selection: Set<Asset.ID>

    init(_ snapshot: LibrarySnapshot) {
        library = snapshot.library
        // Photos keeps hidden items behind Touch ID, so they never leave the app.
        assets = snapshot.assets.filter { !$0.isHidden }
        selection = snapshot.selection
    }

    func call(_ name: String, _ arguments: Arguments) throws -> [[String: Any]] {
        switch name {
        case "get_library_summary": try text(summary())
        case "search_items": try text(search(arguments))
        case "get_item": try text(details(item(arguments)))
        case "get_item_image": try image(arguments)
        case "list_names": try text(names(arguments))
        case "get_selection": try text(selected())
        default: throw ToolError("Unknown tool: \(name)")
        }
    }

    // MARK: - Tools

    private func summary() -> [String: Any] {
        let current = assets.filter { !$0.isTrashed }
        let dates = current.compactMap(\.dateTaken)
        return compact([
            "library": library.url.deletingPathExtension().lastPathComponent,
            "items": current.count,
            "recently_deleted": assets.count - current.count,
            "by_source": Dictionary(grouping: current, by: \.source.rawValue).mapValues(\.count),
            "by_kind": Dictionary(grouping: current, by: \.kind.rawValue).mapValues(\.count),
            "favorites": current.count(where: \.isFavorite),
            "originals_on_this_mac": current.count { $0.originalURL != nil },
            "total_bytes": current.reduce(0) { $0 + ($1.fileSize ?? 0) },
            "earliest": dates.min().map(Self.format),
            "latest": dates.max().map(Self.format),
        ])
    }

    private func search(_ arguments: Arguments) throws -> [String: Any] {
        let filter = try arguments.choice("filter", Self.filters) ?? .library
        let kind = try arguments.choice("kind", Dictionary(uniqueKeysWithValues: Asset.Kind.allCases.map { ($0.rawValue, $0) }))
        let query = try arguments.string("query") ?? ""
        let album = try arguments.string("album")
        let person = try arguments.string("person")
        let keyword = try arguments.string("keyword")
        let from = try arguments.date("taken_from", endOfDay: false)
        let to = try arguments.date("taken_to", endOfDay: true)
        let favorite = try arguments.bool("favorite")
        let onThisMac = try arguments.bool("original_on_this_mac")
        let sort = try arguments.choice("sort", Self.sorts) ?? { .number($0.dateTaken?.timeIntervalSinceReferenceDate) }
        let ascending = try arguments.bool("ascending") ?? false
        let limit = try arguments.int("limit", 1...200) ?? 50
        let offset = try arguments.int("offset", 0...Int.max) ?? 0

        func names(_ names: [String], contain name: String?) -> Bool {
            name.map { name in names.contains { $0.localizedCaseInsensitiveCompare(name) == .orderedSame } } ?? true
        }
        let found = assets.filter { asset in
            filter.includes(asset)
                && (kind == nil || asset.kind == kind)
                && names(asset.albums, contain: album)
                && names(asset.people, contain: person)
                && names(asset.keywords, contain: keyword)
                && (from == nil || asset.dateTaken.map { $0 >= from! } == true)
                && (to == nil || asset.dateTaken.map { $0 < to! } == true)
                && (favorite == nil || asset.isFavorite == favorite)
                && (onThisMac == nil || (asset.originalURL != nil) == onThisMac)
                && asset.matches(query)
        }.sorted(ascending: ascending, by: sort)
        let page = found.dropFirst(offset).prefix(limit)
        return compact([
            "total": found.count,
            "total_bytes": found.reduce(0) { $0 + ($1.fileSize ?? 0) },
            "next_offset": offset + page.count < found.count && !page.isEmpty ? offset + page.count : nil,
            "items": page.map(brief),
        ])
    }

    private func names(_ arguments: Arguments) throws -> [String: Any] {
        let types: [String: @Sendable (Asset) -> [String]] = [
            "albums": { $0.albums }, "people": { $0.people }, "keywords": { $0.keywords },
            "cameras": { $0.camera.name.map { [$0] } ?? [] },
        ]
        guard let type = try arguments.choice("type", types) else { throw ToolError("Missing argument: type") }
        var counts: [String: Int] = [:]
        for asset in assets where !asset.isTrashed {
            for name in type(asset) { counts[name, default: 0] += 1 }
        }
        return ["names": counts.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { ["name": $0.key, "items": $0.value] }]
    }

    private func selected() -> [String: Any] {
        let chosen = assets.filter { selection.contains($0.id) }
        return ["total": chosen.count, "items": chosen.prefix(200).map(brief)]
    }

    private func image(_ arguments: Arguments) throws -> [[String: Any]] {
        let asset = try item(arguments)
        let maxPixels = try arguments.int("max_pixels", 64...2048) ?? 1024
        let data = NSMutableData()
        guard let image = PhotosLibrary.decodeImage(library.previewURLs(for: asset), maxPixels: maxPixels),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw ToolError("There is no local image for this item.") }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ToolError("The image could not be encoded.") }
        return [["type": "image", "data": (data as Data).base64EncodedString(), "mimeType": "image/jpeg"]]
    }

    private func item(_ arguments: Arguments) throws -> Asset {
        guard let id = try arguments.string("id") else { throw ToolError("Missing argument: id") }
        guard let asset = assets.first(where: { $0.id == id }) else { throw ToolError("No item with this id.") }
        return asset
    }

    // MARK: - Output

    private func brief(_ asset: Asset) -> [String: Any] {
        compact([
            "id": asset.id,
            "filename": asset.filename,
            "title": asset.title,
            "kind": asset.kind.rawValue,
            "source": asset.source.rawValue,
            "taken": asset.dateTaken.map(Self.format),
            "bytes": asset.fileSize,
            "width": asset.width,
            "height": asset.height,
            "duration_seconds": asset.duration,
            "favorite": asset.isFavorite ? true : nil,
            "albums": asset.albums.isEmpty ? nil : asset.albums,
            "people": asset.people.isEmpty ? nil : asset.people,
        ])
    }

    private func details(_ asset: Asset) -> [String: Any] {
        let camera = asset.camera
        let more = compact([
            "caption": asset.caption,
            "keywords": asset.keywords.isEmpty ? nil : asset.keywords,
            "added": asset.dateAdded.map(Self.format),
            "modified": asset.dateModified.map(Self.format),
            "deleted": asset.dateTrashed.map(Self.format),
            "taken_utc_offset_seconds": asset.timeZoneOffset,
            "types": asset.types.isEmpty ? nil : asset.types.map(\.rawValue),
            "type": asset.typeIdentifier,
            "favorite": asset.isFavorite,
            "recently_deleted": asset.isTrashed,
            "edited": asset.isEdited,
            "burst": asset.isBurst,
            "original_on_this_mac": asset.originalURL != nil,
            "location": asset.coordinate.map { ["latitude": $0.latitude, "longitude": $0.longitude] },
            "camera": camera.isEmpty ? nil : compact([
                "name": camera.name, "lens": camera.lens, "iso": camera.iso, "aperture": camera.aperture,
                "shutter_seconds": camera.shutterSpeed, "focal_length_mm": camera.focalLength,
                "focal_length_35mm": camera.focalLength35mm,
            ]),
        ])
        return brief(asset).merging(more) { $1 }
    }

    private func text(_ object: [String: Any]) throws -> [[String: Any]] {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return [["type": "text", "text": String(decoding: data, as: UTF8.self)]]
    }

    private func compact(_ values: [String: Any?]) -> [String: Any] { values.compactMapValues { $0 } }

    private static func format(_ date: Date) -> String { date.formatted(.iso8601) }

    // MARK: - Definitions

    /// `AssetFilter.hidden` is left out on purpose.
    private static let filters: [String: AssetFilter] = [
        "library": .library, "personal_library": .personalLibrary, "shared_library": .sharedLibrary,
        "shared_albums": .sharedAlbums, "shared_with_you": .sharedWithYou, "recently_deleted": .recentlyDeleted,
        "everything": .everything,
    ]

    private static let sorts: [String: @Sendable (Asset) -> SortKey] = [
        "taken": { .number($0.dateTaken?.timeIntervalSinceReferenceDate) },
        "added": { .number($0.dateAdded?.timeIntervalSinceReferenceDate) },
        "filename": { .text($0.filename) },
        "size": { .number($0.fileSize.map(Double.init)) },
        "duration": { .number($0.duration) },
        "pixels": { .number(Double($0.pixelCount)) },
    ]

    static let names: Set<String> = [
        "get_library_summary", "search_items", "get_item", "get_item_image", "list_names", "get_selection",
    ]

    static var definitions: [[String: Any]] {
        func option(_ values: some Sequence<String>, _ description: String) -> [String: Any] {
            ["type": "string", "enum": values.sorted(), "description": description]
        }
        func value(_ type: String, _ description: String) -> [String: Any] { ["type": type, "description": description] }
        func tool(
            _ name: String, _ title: String, _ description: String, _ properties: [String: Any] = [:], required: [String] = []
        ) -> [String: Any] {
            [
                "name": name, "title": title, "description": description,
                "inputSchema": [
                    "type": "object", "properties": properties, "required": required, "additionalProperties": false,
                ] as [String: Any],
                "annotations": ["readOnlyHint": true, "openWorldHint": false],
            ]
        }
        let id = value("string", "The item's id, from search_items or get_selection.")
        return [
            tool("get_library_summary", "Library summary",
                 "Counts by source and kind, total size and date range of the open Photos library."),
            tool("search_items", "Search items",
                 "Find photos and videos. All conditions must match. Returns the total count and size of all matches, and one page of items.",
                 [
                    "query": value("string", "Words to find in the filename, title, caption, albums, people, keywords, camera, kind or types (such as Portrait, Cinematic, Spatial, Selfie or HDR)."),
                    "filter": option(filters.keys, "Which part of the library to search. Default: library (personal and shared library, without recently deleted)."),
                    "kind": option(Asset.Kind.allCases.map(\.rawValue), "Only this kind of item."),
                    "album": value("string", "Exact album name, ignoring case."),
                    "person": value("string", "Exact name of a person, ignoring case."),
                    "keyword": value("string", "Exact keyword, ignoring case."),
                    "taken_from": value("string", "Earliest date taken: YYYY-MM-DD in this Mac's time zone, or ISO 8601 with a time and zone."),
                    "taken_to": value("string", "Latest date taken, in the same formats. A plain date includes that whole day."),
                    "favorite": value("boolean", "Only favorites (true) or only non-favorites (false)."),
                    "original_on_this_mac": value("boolean", "Whether the original file is on this Mac rather than only in iCloud."),
                    "sort": option(sorts.keys, "Default: taken."),
                    "ascending": value("boolean", "Default: false, so newest or largest first."),
                    "limit": value("integer", "Items per page, 1 to 200. Default: 50."),
                    "offset": value("integer", "Items to skip; use next_offset from the previous page."),
                 ]),
            tool("get_item", "Item details", "All known metadata of one item, including camera and location.",
                 ["id": id], required: ["id"]),
            tool("get_item_image", "Item image",
                 "A JPEG preview of one item, from files already on this Mac. For a video, a still frame.",
                 ["id": id, "max_pixels": value("integer", "Longest side, 64 to 2048. Default: 1024.")], required: ["id"]),
            tool("list_names", "List names", "All albums, people, keywords or cameras, with how many items each has.",
                 ["type": option(["albums", "people", "keywords", "cameras"], "What to list.")], required: ["type"]),
            tool("get_selection", "Selected items", "The items currently selected in the app's window, up to 200."),
        ]
    }
}

/// Typed access to a tool call's arguments, with errors a model can act on.
struct Arguments {
    private let values: [String: Any]

    init(_ values: [String: Any]) { self.values = values.filter { !($0.value is NSNull) } }

    func string(_ name: String) throws -> String? {
        guard let value = values[name] else { return nil }
        guard let string = value as? String else { throw ToolError("\(name) must be a string.") }
        return string
    }

    func bool(_ name: String) throws -> Bool? {
        guard let value = values[name] else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            throw ToolError("\(name) must be true or false.")
        }
        return number.boolValue
    }

    func int(_ name: String, _ range: ClosedRange<Int>) throws -> Int? {
        guard let value = values[name] else { return nil }
        guard let int = value as? Int, range.contains(int) else {
            throw ToolError(range.upperBound == .max
                ? "\(name) must be a whole number from \(range.lowerBound)."
                : "\(name) must be a whole number from \(range.lowerBound) to \(range.upperBound).")
        }
        return int
    }

    func choice<T>(_ name: String, _ choices: [String: T]) throws -> T? {
        guard let string = try string(name) else { return nil }
        guard let choice = choices[string] else {
            throw ToolError("\(name) must be one of: \(choices.keys.sorted().joined(separator: ", ")).")
        }
        return choice
    }

    /// A plain date means the start of that day here or, for the end of a range, the start of the next.
    func date(_ name: String, endOfDay: Bool) throws -> Date? {
        guard let string = try string(name) else { return nil }
        if let date = try? Date(string, strategy: .iso8601) { return date }
        let day = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
        guard string.count == 10, let start = try? Date(string, strategy: day) else {
            throw ToolError("\(name) must look like 2026-01-31 or 2026-01-31T15:00:00Z.")
        }
        return endOfDay ? Calendar.current.date(byAdding: .day, value: 1, to: start) : start
    }
}
