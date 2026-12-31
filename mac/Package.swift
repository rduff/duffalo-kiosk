// swift-tools-version: 6.0
// The Mac app. `swift build` compiles it; build.sh assembles and signs the .app bundle,
// copying in the page (index.html, styles.css, images/icons, quotes.json) from the repo root.
import PackageDescription

let package = Package(
    name: "DuffaloKiosk",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "DuffaloKiosk",
            path: "Sources/DuffaloKiosk"
        )
    ]
)
