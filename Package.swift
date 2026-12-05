// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "DS785WScannerSuite",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "DS785WCore",
            targets: ["DS785WCore"]
        ),
        .executable(
            name: "ds785w",
            targets: ["DS785WCLI"]
        ),
        .executable(
            name: "DS785WStudio",
            targets: ["DS785WStudio"]
        )
    ],
    targets: [
        .target(
            name: "CDS785WUSB",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation")
            ]
        ),
        .target(
            name: "DS785WCore",
            dependencies: ["CDS785WUSB"],
            // Only frameworks actually used (others are autolinked via `import`). Dropping unused CoreImage,
            // PDFKit and ImageCaptureCore avoids loading/initializing them at every app launch.
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("Accelerate"),
                .linkedFramework("AppKit"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ImageIO"),
                .linkedFramework("Vision"),
                .linkedFramework("Network")
            ]
        ),
        .executableTarget(
            name: "DS785WCLI",
            dependencies: ["DS785WCore"]
        ),
        .executableTarget(
            name: "DS785WStudio",
            dependencies: ["DS785WCore"]
        ),
        .testTarget(
            name: "DS785WCoreTests",
            dependencies: ["DS785WCore"]
        )
    ]
)
