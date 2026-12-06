// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "LightwellKit",
    platforms: [
        .iOS(.v26),
        .macOS(.v15),
    ],
    products: [
        .library(name: "LightwellCore", targets: ["LightwellCore"]),
        .library(name: "LightwellApple", targets: ["LightwellApple"]),
    ],
    targets: [
        .target(
            name: "LightwellCore",
            path: "Sources/LightwellCore"
        ),
        .target(
            name: "LightwellApple",
            dependencies: ["LightwellCore"],
            path: "Sources/LightwellApple",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .testTarget(
            name: "LightwellCoreTests",
            dependencies: ["LightwellCore"],
            path: "Tests/LightwellCoreTests"
        ),
    ],
    swiftLanguageModes: [.v6]
)
