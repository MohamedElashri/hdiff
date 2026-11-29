// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "HDiffTextSupport",
    products: [.library(name: "HDiffTextSupport", targets: ["HDiffTextSupport"])],
    targets: [
        .target(name: "HDiffTextSupport"),
        .testTarget(name: "HDiffTextSupportTests", dependencies: ["HDiffTextSupport"]),
    ]
)
