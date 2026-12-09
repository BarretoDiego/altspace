// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AltSpace",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "AltSpace",
            path: "Sources/AltSpace",
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ApplicationServices"),
            ]
        )
    ]
)
