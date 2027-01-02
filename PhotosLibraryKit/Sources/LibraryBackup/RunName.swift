import Foundation

/// The name of a run and of its folders and log, such as `2027-01-17_2100`. The date in it is the clock for
/// clean-up, so only names of exactly this form count.
public struct RunName: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let description: String
    public let date: Date

    public init(_ date: Date) {
        description = Self.formatter().string(from: date)
        self.date = Self.formatter().date(from: description) ?? date
    }

    public init?(_ name: String) {
        guard name.range(of: #"\A[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{4}\z"#, options: .regularExpression) != nil,
              let date = Self.formatter().date(from: name) else { return nil }
        description = name
        self.date = date
    }

    public static func < (a: RunName, b: RunName) -> Bool { a.description < b.description }

    private static func formatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.isLenient = false
        formatter.dateFormat = "yyyy-MM-dd_HHmm"
        return formatter
    }
}
