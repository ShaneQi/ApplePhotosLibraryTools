// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PhotosLibraryKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "PhotosLibraryKit", targets: ["PhotosLibraryKit"]),
        .library(name: "LibraryMCP", targets: ["LibraryMCP"]),
        .library(name: "LibraryBackup", targets: ["LibraryBackup"]),
    ],
    targets: [
        .target(name: "PhotosLibraryKit"),
        // A local MCP server that lets AI tools query the library.
        .target(name: "LibraryMCP", dependencies: ["PhotosLibraryKit"]),
        // Backs up what iCloud Photos holds to a folder. Only reads from Photos.
        .target(name: "LibraryBackup", dependencies: ["PhotosLibraryKit"], resources: [.copy("Resources")]),
        // Builds small synthetic libraries, for tests and for trying the app without real photos.
        .target(name: "DemoLibrary"),
        .executableTarget(name: "make-demo-library", dependencies: ["DemoLibrary"]),
        .testTarget(name: "PhotosLibraryKitTests", dependencies: ["PhotosLibraryKit", "DemoLibrary"]),
        .testTarget(name: "LibraryMCPTests", dependencies: ["LibraryMCP", "PhotosLibraryKit", "DemoLibrary"]),
        .testTarget(name: "LibraryBackupTests", dependencies: ["LibraryBackup"]),
    ]
)
