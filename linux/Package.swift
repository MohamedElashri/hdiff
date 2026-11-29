// swift-tools-version: 5.10
import PackageDescription

let dependencies: [Package.Dependency] = [
    .package(path: "../shared-swift"),
    .package(url: "https://github.com/moreSwift/swift-cross-ui.git", exact: "0.11.0"),
]
let package = Package(
    name: "HDiffSharedUI",
    dependencies: dependencies,
    targets: [
        .systemLibrary(name: "HDiffCore"),
        .systemLibrary(name: "GtkSnapshotHeaders", pkgConfig: "gtk4"),
        .target(name: "HDiffGtkSnapshot", dependencies: ["GtkSnapshotHeaders"]),
        .executableTarget(
            name: "HDiffSharedUI",
            dependencies: [
                "HDiffCore",
                "HDiffGtkSnapshot",
                .product(name: "HDiffTextSupport", package: "shared-swift"),
                .product(name: "HDiffReleaseSupport", package: "shared-swift"),
                .product(name: "SwiftCrossUI", package: "swift-cross-ui"),
                .product(name: "GtkBackend", package: "swift-cross-ui"),
                .product(name: "Gtk", package: "swift-cross-ui"),
            ]
        ),
        .testTarget(name: "HDiffLinuxTests", dependencies: ["HDiffSharedUI"]),
    ]
)
