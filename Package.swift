// swift-tools-version: 5.9
import PackageDescription

let components = ["Translation", "DesktopBridge", "RegionKit"]
let package = Package(
    name: "SuiYi",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "SuiYi", targets: ["SuiYi"])],
    targets: components.map { .target(name: $0) } + [
        .executableTarget(name: "SuiYi", dependencies: components.map { .byName(name: $0) })
    ] + (components + ["SuiYi"]).map { .testTarget(name: $0 + "Tests", dependencies: [.byName(name: $0)]) }
)
