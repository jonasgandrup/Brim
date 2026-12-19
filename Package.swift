// swift-tools-version: 6.2
import PackageDescription

#if os(Linux)
// Exercise the same Foundation-only sources as the Mac app on cloud runners.
let package = Package(
    name: "Brim",
    targets: [
        .target(name: "Brim", path: "Sources/Brim/Core"),
        .testTarget(name: "BrimTests", dependencies: ["Brim"], path: "Tests/BrimTests/Core")
    ]
)
#else
let package = Package(
    name: "Brim",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Brim", targets: ["Brim"])],
    targets: [
        .executableTarget(name: "Brim", swiftSettings: [.swiftLanguageMode(.v6)]),
        .testTarget(name: "BrimTests", dependencies: ["Brim"])
    ]
)
#endif
