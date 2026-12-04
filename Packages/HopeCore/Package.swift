// swift-tools-version: 6.0
import PackageDescription

// Pure logic for Hope: the prompt builder, model choice, memory cadence and fact parsing.
// No remote dependencies, no I/O, no network. HopeInflate is a tiny in-tree raw-DEFLATE helper
// (system zlib) used to read a zip of photos on the phone.
let package = Package(
    name: "HopeCore",
    platforms: [.iOS(.v18), .macOS(.v14)],
    products: [
        .library(name: "HopeCore", targets: ["HopeCore"]),
    ],
    targets: [
        .target(
            name: "HopeInflate",
            path: "Sources/HopeInflate",
            publicHeadersPath: "include",
            linkerSettings: [.linkedLibrary("z")]
        ),
        .target(
            name: "HopeCore",
            dependencies: ["HopeInflate"],
            linkerSettings: [.linkedLibrary("z")]
        ),
        .testTarget(name: "HopeCoreTests", dependencies: ["HopeCore"]),
    ]
)
