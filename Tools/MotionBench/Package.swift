// swift-tools-version: 5.9
import PackageDescription

// CI only: runs the app's own GIF motion code on a Mac (GIFMotionRender.swift and VideoPipeline.swift
// are symlinks, so it is the same code): Vision optical flow and in-betweens on a synthetic moving
// pattern, warp timing, and the optional AI video model (time per stage and peak memory). Only
// numbers are logged. Never part of the app.
let package = Package(
    name: "MotionBench",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: "../../Packages/HopeCore"),
        // Same commit as the app (Hope.xcodeproj); the privacy guard checks that they match.
        .package(url: "https://github.com/apple/ml-stable-diffusion", revision: "5a170d29cf38e674b80541d7ce22929c6a11cdde"),
    ],
    targets: [
        .executableTarget(
            name: "MotionBench",
            dependencies: [
                "HopeCore",
                .product(name: "StableDiffusion", package: "ml-stable-diffusion"),
            ]
        ),
    ]
)
