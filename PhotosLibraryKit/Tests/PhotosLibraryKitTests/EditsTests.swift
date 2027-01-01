import DemoLibrary
import Foundation
import Testing
@testable import PhotosLibraryKit

/// The edits of one demo asset, read back from a library on disk.
private func edits(
    _ json: String?, _ change: (inout DemoLibrary.DemoAsset) -> Void = { _ in }
) throws -> Edits? {
    var asset = DemoLibrary.DemoAsset()
    asset.edited = true
    asset.edits = json
    change(&asset)
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).photoslibrary")
    defer { try? FileManager.default.removeItem(at: url) }
    try DemoLibrary.create(at: url, assets: [asset])
    let library = PhotosLibrary(url: url)
    return library.edits(for: try #require(try library.loadAssets().first))
}

private func photo(orientation: Int = 1, _ adjustments: String = "") -> String {
    #"{"metadata": {"orientation": \#(orientation)}, "adjustments": [\#(adjustments)]}"#
}

@Test func listsEditsWithDetailsAndSwitches() throws {
    let edits = try #require(try edits(photo("""
        {"identifier": "SmartTone", "enabled": true, "settings": {"auto": true, "inputLight": 0.3, "offsetExposure": 0.4}},
        {"identifier": "SmartColor", "enabled": false, "settings": {"offsetSaturation": 0}},
        {"identifier": "Crop", "enabled": 1, "settings": {"straightenAngle": -1.52, "pitch": 0.1, "yaw": 0}},
        {"identifier": "Effect", "enabled": true, "settings": {"effectName": "3DVividWarm", "effectIntensity": 0.8}},
        {"identifier": "PortraitVideo", "enabled": true, "settings": {"enabled": false}},
        {"identifier": "Trim", "enabled": true, "settings": {"startTime": {"value": 1272, "timescale": 600},
          "endTime": {"value": 39000, "timescale": 600}}},
        {"identifier": "InpaintMasks", "settings": {}},
        {"identifier": "RKNoiseReductionOperation", "enabled": true},
        {"identifier": "SomethingNew", "enabled": true}
        """)))
    #expect(edits.items == [
        .init("Light", detail: "Auto, Exposure"),
        .init("Color", isOn: false),
        .init("Crop", detail: "Straightened 1.5°, Perspective"),
        .init("Filter", detail: "Vivid Warm, 80%"),
        .init("Cinematic", isOn: false),
        .init("Trim", detail: "0:02.1 to 1:05.0"),
        .init("Noise Reduction"),
        .init("Something New"),
    ])
    #expect(edits.isReadable)
    #expect(edits.editor == "Photos")
    #expect(edits.date == Date(timeIntervalSinceReferenceDate: 7200))
}

@Test func findsRotations() throws {
    func rotation(_ original: Int, _ final: Int) throws -> [Edits.Item]? {
        try edits(photo(orientation: final)) { $0.originalOrientation = original }?.items
    }
    #expect(try rotation(6, 6) == [])
    #expect(try rotation(6, 0) == [])
    #expect(try rotation(1, 6) == [.init("Rotate", detail: "90° right")])
    #expect(try rotation(6, 1) == [.init("Rotate", detail: "90° left")])
    #expect(try rotation(6, 8) == [.init("Rotate", detail: "180°")])
    #expect(try rotation(1, 2) == [.init("Flip")])
}

@Test func findsVideoRotationsByShape() throws {
    func rotation(width: Int, height: Int) throws -> [Edits.Item]? {
        try edits(photo(orientation: 6)) {
            ($0.kind, $0.width, $0.height, $0.originalSize) = (1, width, height, (1080, 1920))
        }?.items
    }
    #expect(try rotation(width: 1080, height: 1920) == [])
    #expect(try rotation(width: 1920, height: 1080) == [.init("Rotate")])
}

@Test func explainsMissingAndUnreadableEdits() throws {
    #expect(try edits(nil) == nil)
    #expect(try edits(photo()) { $0.edited = false } == nil)
    let other = try #require(try edits("anything") { ($0.editFormat, $0.editor) = ("com.moke.Annotable", "com.moke.Annotable") })
    #expect(!other.isReadable && other.items.isEmpty && other.editor == "Annotable")
    #expect(try edits("not JSON")?.isReadable == false)
}

/// Opt-in, like `realLibrary`. Prints only how often each edit occurs.
@Test(.enabled(if: ProcessInfo.processInfo.environment["PHOTOS_LIBRARY"] != nil))
func realEdits() throws {
    let library = PhotosLibrary(url: URL(filePath: ProcessInfo.processInfo.environment["PHOTOS_LIBRARY"]!))
    var counts: [String: Int] = [:]
    for asset in try library.loadAssets() where asset.isEdited {
        guard let edits = library.edits(for: asset) else {
            counts["= no details, \(asset.source.rawValue)", default: 0] += 1
            continue
        }
        counts["= \(edits.editor ?? "?")\(asset.isEditedByCamera ? " (automatic)" : "")", default: 0] += 1
        if !edits.isReadable { counts["= unreadable", default: 0] += 1 }
        if edits.isReadable && edits.items.isEmpty { counts["= nothing listed", default: 0] += 1 }
        for item in edits.items { counts["\(item.name) \(item.isOn ? "on" : "off")", default: 0] += 1 }
        for item in edits.items where item.name != "Crop" && item.name != "Trim" && item.name != "Key Photo" {
            if let detail = item.detail { counts["  \(item.name): \(detail)", default: 0] += 1 }
        }
    }
    for (name, count) in counts.sorted(by: { $0.key < $1.key }) { print(count, name) }
}

@Test func onlyOffersToRevertEditedItemsFromTheUsersLibrary() throws {
    let changes: [(inout DemoLibrary.DemoAsset) -> Void] = [
        { $0.edited = true }, { $0.edited = true; $0.inSharedLibrary = true }, { $0.edited = true; $0.editedByCamera = true },
        { _ in }, { $0.edited = true; $0.trashed = true },
        { $0.edited = true; $0.scope = 2; $0.sharedAlbum = "Family" }, { $0.edited = true; $0.scope = 3 },
    ]
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).photoslibrary")
    defer { try? FileManager.default.removeItem(at: url) }
    try DemoLibrary.create(at: url, assets: changes.enumerated().map { index, change in
        var asset = DemoLibrary.DemoAsset()
        asset.filename = "\(index)"
        change(&asset)
        return asset
    })
    #expect(try PhotosLibrary(url: url).loadAssets().filter(\.isRevertable).map(\.filename).sorted() == ["0", "1", "2"])
}
