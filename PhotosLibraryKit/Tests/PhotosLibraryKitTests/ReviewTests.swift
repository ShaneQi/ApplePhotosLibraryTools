import DemoLibrary
import Foundation
import Testing
@testable import PhotosLibraryKit

private func load(_ changes: [(inout DemoLibrary.DemoAsset) -> Void]) throws -> [Asset] {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).photoslibrary")
    defer { try? FileManager.default.removeItem(at: url) }
    let assets = changes.enumerated().map { index, change in
        var asset = DemoLibrary.DemoAsset()
        asset.filename = "\(index)"
        change(&asset)
        return asset
    }
    try DemoLibrary.create(at: url, assets: assets)
    return try PhotosLibrary(url: url).loadAssets().sorted { $0.filename < $1.filename }
}

@Test func onlyOffersItemsFromTheUsersLibrary() throws {
    let assets = try load([
        { _ in }, { $0.inSharedLibrary = true }, { $0.hidden = true },
        { $0.trashed = true }, { $0.scope = 2; $0.sharedAlbum = "Family" }, { $0.scope = 3 },
    ])
    #expect(assets.filter(\.isReviewable).map(\.filename) == ["0", "1", "2"])
}

@Test func everythingWithoutAKeepMarkIsUnkept() throws {
    let assets = try load([{ _ in }, { _ in }, { _ in }, { _ in }])
    var decisions = ReviewDecisions(assets: assets)
    #expect(decisions.isEmpty && decisions.kept.isEmpty)
    #expect(decisions.unkept.map(\.filename) == ["0", "1", "2", "3"])

    decisions.setKept(true, for: assets[2].id)
    decisions.setKept(true, for: assets[0].id)
    decisions.setKept(true, for: assets[0].id) // again changes nothing
    #expect(decisions.kept.map(\.filename) == ["0", "2"])
    #expect(decisions.unkept.map(\.filename) == ["1", "3"])

    decisions.setKept(false, for: assets[0].id)
    decisions.setKept(false, for: assets[1].id) // was not kept
    #expect(decisions.kept.map(\.filename) == ["2"])
    #expect(decisions.unkept.map(\.filename) == ["0", "1", "3"])
}
