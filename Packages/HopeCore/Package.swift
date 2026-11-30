// swift-tools-version: 6.0
import PackageDescription

// Pure logic for Hope: the prompt builder, model choice, memory cadence and fact parsing.
// No dependencies, no I/O, no network.
let package = Package(
    name: "HopeCore",
    platforms: [.iOS(.v18), .macOS(.v14)],
    products: [
        .library(name: "HopeCore", targets: ["HopeCore"]),
    ],
    targets: [
        .target(name: "HopeCore"),
        .testTarget(name: "HopeCoreTests", dependencies: ["HopeCore"]),
    ]
)
