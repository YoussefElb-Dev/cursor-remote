// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PocketIDE",
    platforms: [
        .iOS(.v17),
        .macCatalyst(.v17),
    ],
    products: [
        .library(name: "PocketIDEProtocol", targets: ["PocketIDEProtocol"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.29.0"),
    ],
    targets: [
        .target(
            name: "PocketIDEProtocol",
            dependencies: [
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ],
            path: "Packages/PocketIDEProtocol/Sources"
        ),
    ]
)
