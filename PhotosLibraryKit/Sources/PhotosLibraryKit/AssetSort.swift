import Foundation

public enum SortKey: Sendable {
    case text(String?)
    case number(Double?)
}

extension Array where Element == Asset {
    /// Sorts by one key. Assets without a value go last in both directions, and ties keep a stable,
    /// newest-first order.
    public func sorted(ascending: Bool, by key: (Asset) -> SortKey) -> [Asset] {
        let keys = map(key)
        let ranks = Self.textRanks(keys)
        let values: [Double?] = keys.map {
            switch $0 {
            case .number(let number): number
            case .text(let text): text.flatMap { ranks[$0] }
            }
        }
        let dates = map { $0.dateTaken?.timeIntervalSinceReferenceDate ?? -.infinity }
        return indices.sorted { a, b in
            switch (values[a], values[b]) {
            case let (x?, y?) where x != y: return ascending ? x < y : x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return dates[a] != dates[b] ? dates[a] > dates[b] : self[a].id < self[b].id
            }
        }.map { self[$0] }
    }

    /// Finder-style comparison is slow, so run it once per distinct string and compare ranks after.
    private static func textRanks(_ keys: [SortKey]) -> [String: Double] {
        var distinct: Set<String> = []
        for case .text(let text?) in keys { distinct.insert(text) }
        var ranks: [String: Double] = [:]
        var rank = 0.0
        var previous: String?
        for text in distinct.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            if let previous, previous.localizedStandardCompare(text) != .orderedSame { rank += 1 }
            ranks[text] = rank
            previous = text
        }
        return ranks
    }
}
