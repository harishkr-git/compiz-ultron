// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "compiz-rejuvenated",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .executableTarget(
            name: "CompizRejuvenated",
            path: "Sources/CompizRejuvenated"
        )
    ]
)
