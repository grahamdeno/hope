import XCTest
@testable import HopeCore

/// The AI video mode's scheduler, prompt rules and release manifest (build 19).
final class VideoMotionTests: XCTestCase {
    func testScheduleMatchesTheReference() {
        // diffusers EulerDiscreteScheduler(linear, trailing).set_timesteps(4):
        // timesteps [999, 749, 499, 249], sigmas [25.146116, 6.557212, 2.275962, 0.86702, 0]
        let full = VideoMotion.Schedule(steps: 4, strength: 1)
        XCTAssertEqual(full.timesteps, [999, 749, 499, 249])
        for (a, b) in zip(full.sigmas, [25.146116, 6.557212, 2.275962, 0.86702, 0]) { XCTAssertEqual(a, b, accuracy: 1e-3) }
        // Strength 0.75 starts from his picture at 749 (3 steps).
        let img = VideoMotion.Schedule()
        XCTAssertEqual(img.timesteps, [749, 499, 249])
        XCTAssertEqual(img.sigmas.first!, 6.557212, accuracy: 1e-3)
        XCTAssertEqual(img.inputScale(0), 1 / (6.557212 * 6.557212 + 1).squareRoot(), accuracy: 1e-4)
    }

    func testEulerStepReachesTheCleanPicture() {
        // With a perfect noise prediction, the steps land exactly on the clean value.
        let s = VideoMotion.Schedule()
        let clean: [Float] = [0.5, -1, 2]
        let noise: [Float] = [1, -0.5, 0.25]
        var x = zip(clean, noise).map { $0 + Float(s.sigmas[0]) * $1 }
        for i in 0..<s.timesteps.count { VideoMotion.step(&x, eps: noise, schedule: s, index: i) }
        for (a, b) in zip(x, clean) { XCTAssertEqual(a, b, accuracy: 1e-4) }
    }

    func testNoiseIsSeededAndNormal() {
        var a = VideoMotion.Noise(seed: 7), b = VideoMotion.Noise(seed: 7)
        let xs = (0..<20000).map { _ in a.normal() }
        XCTAssertEqual(xs.prefix(5).map { $0 }, (0..<5).map { _ in b.normal() })
        let mean = xs.reduce(0, +) / Float(xs.count)
        let variance = xs.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(xs.count)
        XCTAssertEqual(mean, 0, accuracy: 0.03)
        XCTAssertEqual(variance, 1, accuracy: 0.05)
    }

    func testPromptKeepsTheAdultRule() {
        XCTAssertEqual(VideoMotion.prompt(description: "SCENE_A"), "SCENE_A, " + VideoMotion.motionWords)
        XCTAssertEqual(VideoMotion.prompt(description: ""), VideoMotion.motionWords)
        XCTAssertNil(VideoMotion.prompt(description: "SCENE_A with a child"))
    }

    func testManifestChecks() {
        func file(_ path: String) -> PrivateModelManifest.File { .init(asset: path.replacingOccurrences(of: "/", with: "_"), path: path, size: 10, sha256: "x") }
        let good = VideoMotion.Manifest(format: 1, name: "video", frames: 16, width: 384, height: 512, files: [
            file("VideoUnet16.mlpackage/Manifest.json"), file("VideoEncoder.mlpackage/Manifest.json"),
            file("VideoDecoder.mlpackage/Manifest.json"), file("TextEncoder.mlpackage/Manifest.json"),
            file("vocab.json"), file("merges.txt"),
        ])
        XCTAssertEqual(good.problems, [])
        XCTAssertEqual(good.packages.count, 4)
        let bad = VideoMotion.Manifest(format: 1, name: "video", frames: 16, width: 512, height: 512, files: [file("../x"), file("vocab.json")])
        XCTAssertTrue(bad.problems.contains { $0.contains("shape") })
        XCTAssertTrue(bad.problems.contains { $0.contains("bad path") })
        XCTAssertTrue(bad.problems.contains { $0.contains("VideoUnet16") })
        XCTAssertTrue(bad.problems.contains { $0.contains("merges") })
    }

    func testStageTextFollowsThePipelineFractions() {
        XCTAssertEqual(VideoMotion.stageText(0.01), "Reading the words")
        XCTAssertEqual(VideoMotion.stageText(0.05), "Reading the picture")
        XCTAssertEqual(VideoMotion.stageText(0.08), "Drawing the motion, step 1 of 3")
        XCTAssertEqual(VideoMotion.stageText(0.08 + 0.7 * 2 / 3), "Drawing the motion, step 3 of 3")
        XCTAssertEqual(VideoMotion.stageText(0.78), "Finishing frame 1 of 16")
        XCTAssertEqual(VideoMotion.stageText(0.78 + 0.22 * 15 / 16), "Finishing frame 16 of 16")
        XCTAssertEqual(VideoMotion.stageText(1), "Writing the GIF")
    }
}
