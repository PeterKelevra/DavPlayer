// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DavCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "DavCore", targets: ["DavCore"])
    ],
    targets: [
        .target(name: "DavCore"),
        .testTarget(name: "DavCoreTests", dependencies: ["DavCore"])
    ]
)
