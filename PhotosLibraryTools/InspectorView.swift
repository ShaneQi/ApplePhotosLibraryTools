import PhotosLibraryKit
import SwiftUI

struct InspectorView: View {
    let assets: [Asset]
    let library: PhotosLibrary

    var body: some View {
        if assets.count == 1, let asset = assets.first {
            AssetInspector(asset: asset, library: library)
        } else if assets.isEmpty {
            ContentUnavailableView("No Selection", systemImage: "info.circle",
                                   description: Text("Select an item to see its info."))
        } else {
            SelectionInspector(assets: assets)
        }
    }
}

private struct SelectionInspector: View {
    let assets: [Asset]

    var body: some View {
        let videos = assets.count { $0.kind.isVideo }
        let size = assets.reduce(0) { $0 + ($1.fileSize ?? 0) }
        let dates = assets.compactMap(\.dateTaken)
        Form {
            Section("\(assets.count.formatted()) Items Selected") {
                InfoRow("Photos", (assets.count - videos).formatted())
                InfoRow("Videos", videos.formatted())
                InfoRow("Total Size", Int64(size).formatted(.byteCount(style: .file)))
                InfoRow("Earliest", dates.min()?.formatted(date: .abbreviated, time: .shortened))
                InfoRow("Latest", dates.max()?.formatted(date: .abbreviated, time: .shortened))
            }
        }
        .formStyle(.grouped)
    }
}

private struct AssetInspector: View {
    let asset: Asset
    let library: PhotosLibrary
    @State private var preview: (id: Asset.ID, image: NSImage?)?

    var body: some View {
        Form {
            Section {
                previewImage
                VStack(alignment: .leading, spacing: 4) {
                    Text(asset.title ?? asset.filename).font(.headline)
                    if let caption = asset.caption { Text(caption).foregroundStyle(.secondary) }
                }
                .textSelection(.enabled)
            }
            Section("General") {
                InfoRow("Filename", asset.filename)
                InfoRow("Kind", asset.isBurst ? "\(asset.kind.rawValue) (burst)" : asset.kind.rawValue)
                InfoRow("Format", asset.formatText)
                InfoRow("Size", asset.fileSize.map { Int64($0).formatted(.byteCount(style: .file)) })
                InfoRow("Dimensions", asset.dimensionsText)
                InfoRow("Duration", asset.durationText)
                InfoRow("Favorite", asset.isFavorite ? "Yes" : "No")
                InfoRow("Source", asset.source.rawValue)
                InfoRow("Status", asset.statusText)
                InfoRow("Original", AssetColumn.onThisMac.text(asset))
            }
            Section("Dates") {
                InfoRow("Taken", asset.dateTaken?.formatted(date: .abbreviated, time: .standard))
                InfoRow("Local Time", localTime)
                InfoRow("Added", asset.dateAdded?.formatted(date: .abbreviated, time: .standard))
                InfoRow("Modified", asset.dateModified?.formatted(date: .abbreviated, time: .standard))
                InfoRow("Deleted", asset.dateTrashed?.formatted(date: .abbreviated, time: .standard))
            }
            if !(asset.albums + asset.people + asset.keywords).isEmpty {
                Section("Organization") {
                    InfoRow("Albums", asset.albums.joined(separator: "\n"))
                    InfoRow("People", asset.people.joined(separator: "\n"))
                    InfoRow("Keywords", asset.keywords.joined(separator: ", "))
                }
            }
            if !asset.camera.isEmpty {
                Section("Camera") {
                    InfoRow("Camera", asset.camera.name)
                    InfoRow("Lens", asset.camera.lens)
                    InfoRow("ISO", asset.camera.iso.map(String.init))
                    InfoRow("Aperture", asset.camera.aperture.map { "ƒ/" + $0.formatted(.number.precision(.fractionLength(0...1))) })
                    InfoRow("Shutter", asset.camera.shutterSpeed.map(Self.shutter))
                    InfoRow("Focal Length", focalLength)
                }
            }
            if let coordinate = asset.coordinate {
                Section("Location") {
                    InfoRow("Coordinates", Self.format(coordinate))
                    Link("Show in Maps", destination: Self.mapsURL(coordinate))
                }
            }
            Section("Identifier") {
                Text(asset.id).font(.caption.monospaced()).textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .task(id: asset.id) {
            let image = await ImageLoader.preview(asset, in: library)
            if !Task.isCancelled { preview = (asset.id, image) }
        }
    }

    private var previewImage: some View {
        // A fixed height, so the fields below don't jump while moving through the list.
        ZStack {
            if let preview, preview.id == asset.id {
                if let image = preview.image {
                    Image(nsImage: image).resizable().scaledToFit()
                        .accessibilityLabel("Preview of \(asset.filename)")
                } else {
                    Label("No preview on this Mac", systemImage: "photo").foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 220)
    }

    /// The time on the clock where it was taken, when that differs from this Mac's time zone.
    private var localTime: String? {
        guard let date = asset.dateTaken, let offset = asset.timeZoneOffset,
              offset != TimeZone.current.secondsFromGMT(for: date),
              let zone = TimeZone(secondsFromGMT: offset) else { return nil }
        var style = Date.FormatStyle(date: .abbreviated, time: .standard)
        style.timeZone = zone
        return "\(date.formatted(style)) (\(zone.abbreviation() ?? "GMT"))"
    }

    private var focalLength: String? {
        guard let length = asset.camera.focalLength else { return nil }
        let text = length.formatted(.number.precision(.fractionLength(0...1))) + " mm"
        return asset.camera.focalLength35mm.map { "\(text) (\($0) mm equivalent)" } ?? text
    }

    private static func shutter(_ seconds: Double) -> String {
        seconds >= 0.5
            ? "\(seconds.formatted(.number.precision(.fractionLength(0...1)))) s" : "1/\(Int((1 / seconds).rounded())) s"
    }

    private static func format(_ coordinate: Asset.Coordinate) -> String {
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(5))
        return "\(coordinate.latitude.formatted(style)), \(coordinate.longitude.formatted(style))"
    }

    private static func mapsURL(_ coordinate: Asset.Coordinate) -> URL {
        URL(string: "https://maps.apple.com/?ll=\(coordinate.latitude),\(coordinate.longitude)&q=Photo")!
    }
}

/// A label and value. Shows nothing when there is no value.
private struct InfoRow: View {
    let label: String
    let value: String?

    init(_ label: String, _ value: String?) {
        self.label = label
        self.value = value
    }

    var body: some View {
        if let value, !value.isEmpty {
            LabeledContent(label) {
                Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
            }
        }
    }
}
