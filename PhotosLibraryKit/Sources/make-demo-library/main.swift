import DemoLibrary
import Foundation

guard CommandLine.arguments.count >= 2 else {
    print("usage: make-demo-library <path>.photoslibrary [count]")
    exit(64)
}
let url = URL(filePath: CommandLine.arguments[1])
let count = CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2]) ?? 200 : 200
guard !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
    print("\(url.path(percentEncoded: false)) already exists")
    exit(73)
}
try DemoLibrary.create(at: url, assets: DemoLibrary.sampleAssets(count: count), withImages: true)
print("Created \(count) assets in \(url.path(percentEncoded: false))")
