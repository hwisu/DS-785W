// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "DS785WScannerSuite",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "ScannerDriverKit",
            targets: ["ScannerDriverKit"]
        ),
        .library(
            name: "DocumentScanPipeline",
            targets: ["DocumentScanPipeline"]
        ),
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
        // Layer 1: Pure hardware scanner driver (USB IOKit, ESC/I-2, eSCL AirScan, Push Scan, model profiles).
        // Strictly free of AppKit, Accelerate, Vision, presets, or UI code so headless daemons & ICA modules can link it directly.
        .target(
            name: "ScannerDriverKit",
            dependencies: ["CDS785WUSB"],
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreServices"),
                .linkedFramework("ImageIO"),
                .linkedFramework("Network")
            ]
        ),
        // Layer 2: Pure document image restoration, Vision OCR, and PDF/TIFF/PNG/JPEG export pipeline.
        // Strictly free of hardware I/O and AppKit.
        .target(
            name: "DocumentScanPipeline",
            dependencies: ["ScannerDriverKit"],
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("Accelerate"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreText"),
                .linkedFramework("ImageIO"),
                .linkedFramework("Vision")
            ]
        ),
        // Layer 3: Headless workflow orchestration, preset persistence, CLI parsing, and LaunchAgent support.
        // Re-exports ScannerDriverKit & DocumentScanPipeline for full backward compatibility; still AppKit-free.
        .target(
            name: "DS785WCore",
            dependencies: ["ScannerDriverKit", "DocumentScanPipeline"],
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ImageIO")
            ]
        ),
        .executableTarget(
            name: "DS785WCLI",
            dependencies: ["ScannerDriverKit", "DocumentScanPipeline", "DS785WCore"]
        ),
        .executableTarget(
            name: "DS785WStudio",
            dependencies: ["ScannerDriverKit", "DocumentScanPipeline", "DS785WCore"]
        ),
        .testTarget(
            name: "DS785WCoreTests",
            dependencies: ["ScannerDriverKit", "DocumentScanPipeline", "DS785WCore"]
        )
    ]
)
