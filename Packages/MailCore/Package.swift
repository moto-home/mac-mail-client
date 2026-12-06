// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MailCore",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "MailCore", targets: ["MailCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0")
    ],
    targets: [
        .target(
            name: "MailCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")]
        ),
        .testTarget(
            name: "MailCoreTests",
            dependencies: ["MailCore"]
        )
    ]
)
