// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LibTorrent",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "LibTorrent", targets: ["LibTorrent", "LibTorrentLink"])
    ],
    targets: [
        .binaryTarget(
            name: "LibTorrent",
            path: "LibTorrent.xcframework"
        ),
        .target(
            name: "LibTorrentLink",
            dependencies: ["LibTorrent"],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("iconv"),
                .linkedLibrary("z"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
    ]
)
