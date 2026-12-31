import AVFoundation
import PhotosLibraryKit
import SwiftUI

/// One run of review mode. Nothing changes in Photos until `finish`.
@MainActor @Observable
final class ReviewSession {
    enum End {
        /// Whether anything was deleted, and so the list needs reading again.
        case finished(didDelete: Bool)
        case cancelled
    }

    let library: PhotosLibrary
    /// Selected items left out because they can't be deleted from here.
    let skippedCount: Int
    let canDelete: Bool
    let downloads: ReviewDownloads
    private(set) var decisions: ReviewDecisions
    private(set) var index = 0
    /// Whether one item fills the window, rather than the grid.
    var showsSingle = false
    /// How many tiles fit in a row, for moving up and down.
    var columns = 1
    private(set) var isDeleting = false
    var message: Message?
    private let onEnd: (End) -> Void

    struct Message {
        let title: String
        let text: String
        /// Set when the review is over once the message is read.
        var end: End?
    }

    init(assets: [Asset], skippedCount: Int, library: PhotosLibrary, onEnd: @escaping (End) -> Void) {
        decisions = ReviewDecisions(assets: assets)
        self.skippedCount = skippedCount
        self.library = library
        let downloads = ReviewDownloads(library: library)
        self.downloads = downloads
        self.onEnd = {
            downloads.cancel()
            onEnd($0)
        }
        canDelete = SystemPhotos.isSystemLibrary(library)
        // Photos only downloads for its own library, too.
        if canDelete { downloads.start(assets) { [weak self] in self?.index ?? 0 } }
    }

    var assets: [Asset] { decisions.assets }
    var current: Asset { assets[index] }

    /// The full video, if it is here.
    func video(for asset: Asset) -> AVAsset? {
        library.fullURL(for: asset).map { AVURLAsset(url: $0) } ?? downloads.videos[asset.id]
    }

    func move(by offset: Int) {
        let target = index + offset
        if assets.indices.contains(target) { index = target }
    }

    func select(_ index: Int) { self.index = index }

    func decide(_ decision: ReviewDecisions.Decision?, for asset: Asset? = nil) {
        guard !isDeleting else { return }
        decisions[(asset ?? current).id] = decision
    }

    /// For the arrow keys: takes back the opposite decision before making this one.
    func step(toward decision: ReviewDecisions.Decision) {
        if !isDeleting { decisions.step(toward: decision, for: current.id) }
    }

    /// For buttons, where a second click takes the decision back.
    func toggle(_ decision: ReviewDecisions.Decision, for asset: Asset) {
        decide(decisions[asset.id] == decision ? nil : decision, for: asset)
    }

    func cancel() { onEnd(.cancelled) }

    func finish() {
        guard !isDeleting else { return }
        let rejected = decisions.rejected
        guard !rejected.isEmpty else { return onEnd(.finished(didDelete: false)) }
        isDeleting = true
        Task {
            defer { isDeleting = false }
            do {
                switch try await SystemPhotos.delete(rejected, from: library) {
                case .cancelled: break
                case .deleted(let skipped) where skipped.isEmpty: onEnd(.finished(didDelete: true))
                case .deleted(let skipped):
                    let names = skipped.prefix(5).map(\.filename).joined(separator: ", ")
                    message = Message(
                        title: skipped.count == 1 ? "1 Item Wasn’t Deleted" : "\(skipped.count) Items Weren’t Deleted",
                        text: "Photos doesn’t let this app delete \(names)\(skipped.count > 5 ? " and others" : "").",
                        end: .finished(didDelete: skipped.count < rejected.count))
                }
            } catch {
                message = Message(title: "Can’t Delete", text: "\(error.localizedDescription) Nothing was deleted.")
            }
        }
    }

    func dismissMessage() {
        let end = message?.end
        message = nil
        if let end { onEnd(end) }
    }
}
