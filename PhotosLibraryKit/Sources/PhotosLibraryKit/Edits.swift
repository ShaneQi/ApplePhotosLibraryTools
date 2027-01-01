import Foundation

/// What was done to an edited asset, from the file Photos keeps beside its rendered version.
public struct Edits: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public let name: String
        /// Such as the filter's name or the sliders that were moved.
        public let detail: String?
        /// Photos keeps the settings of an edit that was switched off.
        public let isOn: Bool

        init(_ name: String, detail: String? = nil, isOn: Bool = true) {
            self.name = name
            self.detail = detail
            self.isOn = isOn
        }
    }

    public let items: [Item]
    /// The app that saved the edits, such as "Photos".
    public let editor: String?
    public let date: Date?
    /// False when another app, or a newer Photos, saved them in a format this can't read.
    public let isReadable: Bool
}

extension Asset {
    /// Whether its edits can be removed. Leaves out deleted items, and shared album items, which belong to someone else.
    public var isRevertable: Bool { isEdited && source.isLibrary && !isTrashed }
}

extension PhotosLibrary {
    /// Reads an asset's edits. Nil when it has none, or when their details aren't on this Mac.
    public func edits(for asset: Asset) -> Edits? {
        guard asset.isEdited, let data = try? Data(contentsOf: editsURL(for: asset)) else { return nil }
        return Edits(data, asset: asset)
    }
}

extension Edits {
    private typealias Settings = [String: Any]

    /// Apple doesn't document this format, so everything in it is optional and unknown edits keep their own name.
    init?(_ data: Data, asset: Asset) {
        guard let file = Self.propertyList(data) else { return nil }
        let format = file["adjustmentFormatIdentifier"] as? String ?? ""
        let content = file["adjustmentData"] as? Data ?? Data()
        editor = Self.editorName(file["adjustmentEditorBundleID"] as? String, format: format)
        date = file["adjustmentTimestamp"] as? Date

        switch format {
        case "com.apple.photo":
            let photo = Self.photoEdits(content)
            isReadable = photo != nil
            var items = photo?.items ?? []
            let isCropped = items.contains { $0.name == "Crop" && $0.isOn }
            if let rotation = Self.rotation(to: photo?.orientation, isCropped: isCropped, asset) { items.append(rotation) }
            self.items = items
        case "com.apple.video.slomo":
            let slowMotion = Self.propertyList(content)?["slowMotion"] as? Settings
            isReadable = slowMotion != nil
            items = slowMotion.map { [Item("Slo-mo", detail: Self.number($0["rate"]).map(Self.speed))] } ?? []
        case "com.apple.Markup", "com.apple.PaperKit.Markup":
            isReadable = true
            items = [Item("Markup")]
        default:
            isReadable = false
            items = []
        }
    }

    /// The names of the edits that are switched on, and of the Live Photo effect, in one of Photos' own files. Nil when it can't be read.
    static func namesInUse(at url: URL) -> Set<String>? {
        guard let data = try? Data(contentsOf: url), let file = propertyList(data),
              file["adjustmentFormatIdentifier"] as? String == "com.apple.photo",
              let content = file["adjustmentData"] as? Data, let photo = photoEdits(content) else { return nil }
        let used = photo.items.filter(\.isOn)
        return Set(used.map(\.name) + used.filter { $0.name == "Live Photo Effect" }.compactMap(\.detail))
    }

    private static func photoEdits(_ content: Data) -> (items: [Item], orientation: Int?)? {
        let json = (try? (content as NSData).decompressed(using: .zlib) as Data) ?? content
        guard let photo = (try? JSONSerialization.jsonObject(with: json)) as? Settings,
              let adjustments = photo["adjustments"] as? [Settings] else { return nil }
        return (adjustments.compactMap(item), (photo["metadata"] as? Settings)?["orientation"] as? Int)
    }

    // MARK: - Items

    private static func item(_ adjustment: Settings) -> Item? {
        guard let identifier = adjustment["identifier"] as? String else { return nil }
        let settings = adjustment["settings"] as? Settings ?? [:]
        var name = identifier
        var detail: String?

        switch identifier {
        // Data that belongs to Clean Up, not edits of their own.
        case "InpaintMasks", "GeneratedTiles": return nil
        case "SmartTone":
            name = "Light"
            detail = sliders(adjustment, [
                ("inputLight", "Overall"), ("offsetLocalLight", "Brilliance"), ("offsetExposure", "Exposure"),
                ("offsetHighlights", "Highlights"), ("offsetShadows", "Shadows"), ("offsetBrightness", "Brightness"),
                ("offsetContrast", "Contrast"), ("offsetBlackPoint", "Black Point"),
            ])
        case "SmartColor":
            name = "Color"
            detail = sliders(adjustment, [
                ("inputColor", "Overall"), ("offsetSaturation", "Saturation"), ("offsetContrast", "Vibrance"),
                ("offsetCast", "Cast"),
            ])
        case "WhiteBalance": name = "White Balance"
        case "Crop":
            var details: [String] = []
            if let angle = number(settings["straightenAngle"]), abs(angle) >= 0.05 {
                details.append("Straightened \(abs(angle).formatted(.number.precision(.fractionLength(0...1))))°")
            }
            if [settings["pitch"], settings["yaw"]].contains(where: { abs(number($0) ?? 0) > 0.001 }) {
                details.append("Perspective")
            }
            detail = list(details)
        case "Effect":
            name = "Filter"
            detail = (settings["effectName"] as? String).map { words($0.replacing(/^3D/, with: "")) }
            if let amount = number(settings["effectIntensity"]), amount < 0.995 {
                detail = list([detail, amount.formatted(.percent.precision(.fractionLength(0)))].compactMap { $0 })
            }
        case "DepthEffect":
            name = "Portrait"
            detail = number(settings["aperture"]).map { "ƒ/" + $0.formatted(.number.precision(.fractionLength(0...1))) }
        case "PortraitEffect":
            name = "Portrait Lighting"
            detail = [
                "StudioV2": "Studio Light", "ContourV2": "Contour Light", "StageV2": "Stage Light",
                "BlackoutMono": "Stage Light Mono",
            ][settings["portraitEffectFilterName"] as? String ?? ""]
        case "PortraitVideo": name = "Cinematic"
        case "CinematicAudio": name = "Audio Mix"
        case "SemanticStyle":
            name = "Photographic Style"
            detail = (settings["cast"] as? String).map(words)
        case "AutoLoop":
            name = "Live Photo Effect"
            detail = (settings["flavor"] as? String).map { ["AutoLoop": "Loop", "Mirror": "Bounce"][$0] ?? words($0) }
        case "Trim":
            if let start = seconds(settings["startTime"]), let end = seconds(settings["endTime"]) {
                detail = "\(clock(start)) to \(clock(end))"
            }
        case "VideoPosterFrame":
            name = "Key Photo"
            detail = seconds(settings["time"]).map { "At \(clock($0))" }
        case "Inpaint": name = "Clean Up"
        // Edits made in Aperture, iPhoto and early versions of Photos.
        case "DGDefinition2Operation": name = "Definition"
        case "DGVignetteEffectOperation": name = "Vignette"
        case "RKProSharpenOperation": name = "Sharpen"
        default: name = words(identifier.replacing(/^(RK|DG)|Operation$/, with: ""))
        }
        return Item(name, detail: detail, isOn: isOn(adjustment))
    }

    /// Some edits have a second switch inside their settings.
    private static func isOn(_ adjustment: Settings) -> Bool {
        let inner = (adjustment["settings"] as? Settings)?["enabled"] as? Bool
        return adjustment["enabled"] as? Bool != false && inner != false
    }

    /// "Auto", and the names of the sliders that aren't at zero.
    private static func sliders(_ adjustment: Settings, _ names: [(key: String, name: String)]) -> String? {
        let settings = adjustment["settings"] as? Settings ?? [:]
        // Auto moves the overall slider itself.
        let isAuto = settings["auto"] as? Bool == true
            || (settings["auto"] == nil && (adjustment["auto"] as? Settings)?["current"] as? String == "auto")
        let moved = names.filter { abs(number(settings[$0.key]) ?? 0) > 0.001 && !(isAuto && $0.name == "Overall") }
        return list((isAuto ? ["Auto"] : []) + moved.map(\.name))
    }

    /// Photos records a rotation as the final orientation (EXIF numbering) rather than as an edit.
    private static func rotation(to orientation: Int?, isCropped: Bool, _ asset: Asset) -> Item? {
        guard let orientation, let original = asset.original else { return nil }
        if asset.kind.isVideo {
            // The library doesn't have a video's own orientation, so only a change of shape shows a rotation.
            let changedShape = (original.width > original.height) != (asset.width > asset.height)
            return changedShape && !isCropped && original.width != original.height && asset.width != asset.height
                ? Item("Rotate") : nil
        }
        // Clockwise degrees and mirroring for each orientation. 0 means it wasn't recorded.
        let turns = [1: (0, false), 2: (0, true), 3: (180, false), 4: (180, true),
                     5: (270, true), 6: (90, false), 7: (90, true), 8: (270, false)]
        guard let to = turns[orientation], let from = turns[original.orientation], to != from else { return nil }
        if to.1 != from.1 { return Item("Flip") }
        return Item("Rotate", detail: [90: "90° right", 180: "180°", 270: "90° left"][(to.0 - from.0 + 360) % 360])
    }

    // MARK: - Values

    private static func editorName(_ bundleID: String?, format: String) -> String? {
        let identifier = bundleID.flatMap { $0.isEmpty ? nil : $0 } ?? format
        return switch identifier.lowercased() {
        case "com.apple.camera", "com.apple.video.slomo": "Camera"
        case "com.apple.mobileslideshow", "com.apple.photos", "com.apple.photo": "Photos"
        case "screenshotservices", "com.apple.screenshotservicesservice": "Screenshot"
        case "": nil
        // The last part of a bundle identifier is usually the app's name.
        default: identifier.split(separator: ".").last.map(String.init)
        }
    }

    private static func propertyList(_ data: Data) -> Settings? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? Settings
    }

    private static func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

    /// A Core Media time saved as a dictionary.
    private static func seconds(_ value: Any?) -> Double? {
        guard let time = value as? Settings, let value = number(time["value"]),
              let scale = number(time["timescale"]), scale > 0 else { return nil }
        return value / scale
    }

    private static func clock(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: seconds < 3600
            ? .minuteSecond(padMinuteToLength: 1, fractionalSecondsLength: 1)
            : .hourMinuteSecond(padHourToLength: 1, fractionalSecondsLength: 1)))
    }

    private static func speed(_ rate: Double) -> String {
        rate > 0 && rate < 1 ? "1/\(Int((1 / rate).rounded())) speed" : "\(rate.formatted())× speed"
    }

    private static func list(_ parts: [String]) -> String? { parts.isEmpty ? nil : parts.joined(separator: ", ") }

    /// "LongExposure" as "Long Exposure".
    private static func words(_ name: String) -> String {
        name.replacing(/([a-z0-9])([A-Z])/) { "\($0.1) \($0.2)" }
    }
}
