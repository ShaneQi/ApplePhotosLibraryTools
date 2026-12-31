extension Asset {
    /// Whether review mode can offer to delete it. Leaves out what is deleted already, and shared album
    /// items: those belong to someone else, or are gone at once without going to Recently Deleted.
    public var isReviewable: Bool { source.isLibrary && !isTrashed }
}

/// Which items of a review the user wants to keep. Changes nothing in Photos by itself.
public struct ReviewDecisions: Sendable {
    /// In the order they were listed.
    public private(set) var assets: [Asset]
    private var keptIDs: Set<Asset.ID> = []

    public init(assets: [Asset]) { self.assets = assets }

    /// Puts items at the end, without a keep mark. Leaves out the ones that are there already.
    public mutating func add(_ more: [Asset]) {
        let present = Set(assets.map(\.id))
        assets += more.filter { !present.contains($0.id) }
    }

    public func isKept(_ id: Asset.ID) -> Bool { keptIDs.contains(id) }

    public mutating func setKept(_ isKept: Bool, for id: Asset.ID) {
        if isKept { keptIDs.insert(id) } else { keptIDs.remove(id) }
    }

    public var isEmpty: Bool { keptIDs.isEmpty }
    public var kept: [Asset] { assets.filter { keptIDs.contains($0.id) } }
    /// Everything without a keep mark: what finishing the review deletes.
    public var unkept: [Asset] { assets.filter { !keptIDs.contains($0.id) } }
}
