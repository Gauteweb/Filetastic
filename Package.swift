// swift-tools-version:5.10
import PackageDescription

// Filetastic: filutforsker for macOS i samme stil som FediMactastic. Bygges med ./build-app.sh (krever bare Command Line Tools).
let package = Package(
    name: "Filetastic",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Filetastic",
            path: "Sources/Filetastic"
        ),
    ]
)
