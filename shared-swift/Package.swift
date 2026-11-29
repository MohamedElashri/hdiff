// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "HDiffTextSupport",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "HDiffTextSupport", targets: ["HDiffTextSupport"]),
        .library(name: "HDiffReleaseSupport", targets: ["HDiffReleaseSupport"]),
    ],
    targets: [
        .target(name: "HDiffTextSupport"),
        .target(name: "HDiffReleaseSupport"),
        .testTarget(name: "HDiffTextSupportTests", dependencies: ["HDiffTextSupport"]),
        .testTarget(name: "HDiffReleaseSupportTests", dependencies: ["HDiffReleaseSupport"]),
    ]
)
