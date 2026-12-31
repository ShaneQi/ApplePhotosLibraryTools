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

@Test func undecidedItemsAreNeverRejected() throws {
    let assets = try load([{ _ in }, { _ in }, { _ in }, { _ in }])
    var decisions = ReviewDecisions(assets: assets)
    #expect(decisions.isEmpty && decisions.rejected.isEmpty)

    decisions[assets[0].id] = .keep
    decisions[assets[1].id] = .delete
    decisions[assets[2].id] = .delete
    decisions[assets[2].id] = .keep // the last decision counts
    #expect(decisions.kept.map(\.filename) == ["0", "2"])
    #expect(decisions.rejected.map(\.filename) == ["1"])
    #expect(decisions.undecided.map(\.filename) == ["3"])

    decisions[assets[1].id] = nil
    #expect(decisions.rejected.isEmpty)
}

@Test func steppingTakesBackTheOppositeDecisionFirst() throws {
    let assets = try load([{ _ in }])
    let id = assets[0].id
    var decisions = ReviewDecisions(assets: assets)
    func step(_ decision: ReviewDecisions.Decision) -> ReviewDecisions.Decision? {
        decisions.step(toward: decision, for: id)
        return decisions[id]
    }
    #expect(step(.delete) == .delete)
    #expect(step(.delete) == .delete)
    #expect(step(.keep) == nil)
    #expect(step(.keep) == .keep)
    #expect(step(.keep) == .keep)
    #expect(step(.delete) == nil)
    #expect(step(.delete) == .delete)
}
