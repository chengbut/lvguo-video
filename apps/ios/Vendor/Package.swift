// swift-tools-version: 5.9
import PackageDescription

// LibTorrent 本地二进制包：xcframework 由 CI 的
// scripts/build-libtorrent.sh 现编产出到本目录
// （gitignore，不进仓库），App 工程以本地 Swift
// 包依赖正式挂入，import LibTorrent 失败直接
// 编译报错，不静默跳过。
let package = Package(
    name: "LibTorrent",
    platforms: [.iOS(.v15)],
    products: [
        .library(name: "LibTorrent", targets: ["LibTorrent"])
    ],
    targets: [
        .binaryTarget(
            name: "LibTorrent",
            path: "LibTorrent.xcframework"
        )
    ]
)
