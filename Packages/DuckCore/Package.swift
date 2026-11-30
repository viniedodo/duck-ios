// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "DuckCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "DuckCore", targets: ["DuckCore"]),
        .executable(name: "duck-probe", targets: ["DuckProbe"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio-ssh.git", from: "0.15.2"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.80.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"6.0.0"),
    ],
    targets: [
        .target(
            name: "DuckCore",
            dependencies: [
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
            ]
        ),
        .executableTarget(name: "DuckProbe", dependencies: ["DuckCore"]),
        .testTarget(name: "DuckCoreTests", dependencies: ["DuckCore", .product(name: "Crypto", package: "swift-crypto")]),
    ]
)
