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
    @State private var edits: (id: Asset.ID, value: Edits?)?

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
                InfoRow("Kind", asset.kind.rawValue)
                InfoRow("Types", AssetColumn.types.text(asset))
                InfoRow("Format", asset.formatText)
                InfoRow("Size", asset.fileSize.map { Int64($0).formatted(.byteCount(style: .file)) })
                InfoRow("Dimensions", asset.dimensionsText)
                InfoRow("Duration", asset.durationText)
                InfoRow("Favorite", asset.isFavorite ? "Yes" : "No")
                InfoRow("Source", asset.source.rawValue)
                InfoRow("Status", asset.statusText)
                InfoRow("Original", AssetColumn.onThisMac.text(asset))
            }
            if asset.isEdited, let edits, edits.id == asset.id { editsSection(edits.value) }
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
        // Watches the date too, so reloading the library picks up edits made in Photos.
        .task(id: [asset.id, asset.dateModified?.description]) {
            let value = await Task.detached(priority: .userInitiated) { [asset, library] in library.edits(for: asset) }.value
            if !Task.isCancelled { edits = (asset.id, value) }
        }
        .task(id: asset.id) {
            let image = await ImageLoader.image(asset, .largeTile, in: library)
            if !Task.isCancelled { preview = (asset.id, image) }
        }
    }

    private func editsSection(_ edits: Edits?) -> some View {
        Section("Edits") {
            if let edits {
                ForEach(Array(edits.items.enumerated()), id: \.offset) { _, item in
                    LabeledContent {
                        Text(item.isOn ? "On" : "Off")
                            .foregroundStyle(item.isOn ? .primary : .tertiary)
                    } label: {
                        Text(item.name)
                        if let detail = item.detail { Text(detail) }
                    }
                }
                if !edits.isReadable {
                    Text("Saved in a format this app can’t read.").foregroundStyle(.secondary)
                } else if edits.items.isEmpty {
                    Text("Photos marks this item as edited but lists no edits.").foregroundStyle(.secondary)
                }
                InfoRow("Edited In", edits.editor.map { asset.isEditedByCamera ? "\($0) (automatic)" : $0 })
                InfoRow("Edited On", edits.date?.formatted(date: .abbreviated, time: .shortened))
            } else {
                Text("The details aren’t on this Mac.").foregroundStyle(.secondary)
            }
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
