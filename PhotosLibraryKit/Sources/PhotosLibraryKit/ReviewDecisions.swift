extension Asset {
    /// Whether review mode can offer to delete it. Leaves out what is deleted already, and shared album
    /// items: those belong to someone else, or are gone at once without going to Recently Deleted.
    public var isReviewable: Bool { source.isLibrary && !isTrashed }
}

/// What the user has decided about each item in a review. Changes nothing in Photos by itself.
public struct ReviewDecisions: Sendable {
    public enum Decision: Sendable { case keep, delete }

    /// In the order they were listed.
    public let assets: [Asset]
    private var decisions: [Asset.ID: Decision] = [:]

    public init(assets: [Asset]) { self.assets = assets }

    public subscript(id: Asset.ID) -> Decision? {
        get { decisions[id] }
        set { decisions[id] = newValue }
    }

    /// Moves one step toward a decision. The opposite decision is taken back first, so changing
    /// from delete to keep takes two steps.
    public mutating func step(toward decision: Decision, for id: Asset.ID) {
        let isOpposite = decisions[id] != nil && decisions[id] != decision
        decisions[id] = isOpposite ? nil : decision
    }

    public var isEmpty: Bool { decisions.isEmpty }
    public var kept: [Asset] { assets.filter { decisions[$0.id] == .keep } }
    public var rejected: [Asset] { assets.filter { decisions[$0.id] == .delete } }
    public var undecided: [Asset] { assets.filter { decisions[$0.id] == nil } }
}
