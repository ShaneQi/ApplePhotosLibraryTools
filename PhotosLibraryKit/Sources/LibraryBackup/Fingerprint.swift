import CryptoKit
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

    /// Calculates it the way iCloud Photos does.
    public init(contentsOf url: URL) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        // Read what is really stored, not what the Mac still remembers of writing it.
        _ = fcntl(file.fileDescriptor, F_NOCACHE, 1)
        var hash = Insecure.SHA1()
        hash.update(data: Data("com.apple.XattrObjectSalt\0com.apple.DataObjectSalt\0".utf8))
        while try autoreleasepool(invoking: {
            try Task.checkCancellation()
            guard let data = try file.read(upToCount: 4 << 20), !data.isEmpty else { return false }
            hash.update(data: data)
            return true
        }) {}
        rawValue = (Data([1]) + Data(hash.finalize())).base64EncodedString()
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
