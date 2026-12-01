// swift-tools-version: 5.9
import PackageDescription

// CI only: renders one picture with each photo model on a Mac, through the app's own
// ImageEngine.swift (a symlink, so the pipeline code and settings are the same), and fails when the
// picture is blank, near-uniform, a structureless texture or has NaNs. Never part of the app.
let package = Package(
    name: "ImageSmoke",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../../Packages/HopeCore"),
        // Same commit as the app (Hope.xcodeproj); the privacy guard checks that they match.
        .package(url: "https://github.com/apple/ml-stable-diffusion", revision: "5a170d29cf38e674b80541d7ce22929c6a11cdde"),
    ],
    targets: [
        .executableTarget(
            name: "ImageSmoke",
            dependencies: [
                "HopeCore",
                .product(name: "StableDiffusion", package: "ml-stable-diffusion"),
            ]
        ),
    ]
)
