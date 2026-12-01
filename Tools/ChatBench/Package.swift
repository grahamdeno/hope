// swift-tools-version: 5.9
import PackageDescription

// CI only: times her replies on a Mac through the app's own LLMEngine.swift (a symlink, so the
// cache, draft and sampling code is the same): time to the first token and tokens per second, with
// and without the build 14 speed work, and how well the yes/no classifier sorts a neutral labeled
// set. Placeholder text only. Never part of the app.
let package = Package(
    name: "ChatBench",
    platforms: [.macOS("15.0")],
    dependencies: [
        .package(path: "../../Packages/HopeCore"),
        // Same commit as the app (Hope.xcodeproj); the privacy guard checks that they match.
        .package(url: "https://github.com/tattn/LocalLLMClient", revision: "b68f71244baf308469a190cce4f54edf2fde4887"),
    ],
    targets: [
        .executableTarget(
            name: "ChatBench",
            dependencies: [
                "HopeCore",
                .product(name: "LocalLLMClientLlama", package: "LocalLLMClient"),
            ],
            // LocalLLMClient's llama module is C++ (the app sets the same in Hope.xcodeproj).
            swiftSettings: [.interoperabilityMode(.Cxx)]
        ),
    ]
)
