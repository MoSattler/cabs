// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CabsKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "CabsKit", targets: ["CabsKit"]),
    ],
    targets: [
        .target(name: "CabsKit"),
        .testTarget(name: "CabsKitTests", dependencies: ["CabsKit"], resources: [.copy("Fixtures")]),
    ]
)
