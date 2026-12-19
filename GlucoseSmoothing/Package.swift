// swift-tools-version:5.9
import PackageDescription

// The smoothing core, dependency-free so `swift test --package-path GlucoseSmoothing` runs it alone.
let package = Package(
    name: "GlucoseSmoothingCore",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        .library(name: "GlucoseSmoothingCore", targets: ["GlucoseSmoothingCore"])
    ],
    targets: [
        .target(name: "GlucoseSmoothingCore"),
        .testTarget(
            name: "GlucoseSmoothingCoreTests",
            dependencies: ["GlucoseSmoothingCore"]
        )
    ]
)
