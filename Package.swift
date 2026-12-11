// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "compiz-ultron",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .executableTarget(
            name: "CompizUltron",
            path: "Sources/CompizUltron"
        )
    ]
)
