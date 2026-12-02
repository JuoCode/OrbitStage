// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "OrbitStage",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "OrbitStage", targets: ["OrbitStage"])
    ],
    targets: [
        .executableTarget(
            name: "OrbitStage",
            path: "Sources/OrbitStage",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Carbon")
            ]
        )
    ]
)
