// swift-tools-version:5.10
import PackageDescription

// Target names are neutral on purpose: the product name lives only in branding.env.
let package = Package(
    name: "GrabwellCapture",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "MacApp", targets: ["MacApp"])],
    targets: [
        // Capture logic with no interface: settings, file names, recording presets, text layout, geometry.
        .target(name: "CaptureCore"),
        .testTarget(name: "CaptureCoreTests", dependencies: ["CaptureCore"]),
        // The menu bar app.
        .executableTarget(name: "MacApp", dependencies: ["CaptureCore"]),
    ]
)
