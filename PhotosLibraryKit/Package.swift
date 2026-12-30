// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PhotosLibraryKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "PhotosLibraryKit", targets: ["PhotosLibraryKit"]),
    ],
    targets: [
        .target(name: "PhotosLibraryKit"),
        // Builds small synthetic libraries, for tests and for trying the app without real photos.
        .target(name: "DemoLibrary"),
        .executableTarget(name: "make-demo-library", dependencies: ["DemoLibrary"]),
        .testTarget(name: "PhotosLibraryKitTests", dependencies: ["PhotosLibraryKit", "DemoLibrary"]),
    ]
)
