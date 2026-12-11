// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AltSpace",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Auto-update (MIT, GPL-compatible; see CREDITS.md). Pinned exactly: build.sh embeds the
        // framework and re-signs its helpers, and the release workflow uses the sign_update tool
        // that ships in the same package artifact, so one bump here updates all three.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        .executableTarget(
            name: "AltSpace",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/AltSpace",
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ApplicationServices"),
                // Sparkle.framework: next to the binary in .build (swift run, self-tests) and in
                // Contents/Frameworks inside AltSpace.app (build.sh embeds it there).
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                              "-Xlinker", "-rpath", "-Xlinker", "@loader_path"]),
            ]
        )
    ]
)
