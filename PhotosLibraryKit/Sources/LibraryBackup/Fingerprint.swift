import Foundation

/// The code iCloud Photos calculates from a file's contents: 28 characters of Base64.
public struct Fingerprint: Hashable, Sendable {
    /// As iCloud's database has it, so it can contain `/` and `+`.
    public let rawValue: String

    public init?(_ rawValue: String) {
        guard rawValue.utf8.count == 28, rawValue.utf8.allSatisfy({ Self.isBase64($0) }) else { return nil }
        self.rawValue = rawValue
    }

    /// Reads the name of a file in the backup: the fingerprint and one ending.
    public init?(fileName: String) {
        let parts = fileName.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].isEmpty, !parts[0].contains(where: { $0 == "/" || $0 == "+" }) else { return nil }
        self.init(parts[0].replacingOccurrences(of: "_", with: "/").replacingOccurrences(of: "-", with: "+"))
    }

    /// The name of its file in the backup, without the ending. A file name can't contain `/`.
    public var fileStem: String {
        rawValue.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
    }

    /// Its folder in the backup: the third and fourth characters, because the first two barely vary. In lower
    /// case, because a Mac may treat `kQ` and `kq` as the same folder.
    public var folder: String { String(fileStem.dropFirst(2).prefix(2)).lowercased() }

    private static func isBase64(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
             UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "+"), UInt8(ascii: "/"): true
        default: false
        }
    }
}
