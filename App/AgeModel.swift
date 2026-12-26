import CoreGraphics
import CoreImage
import CoreML
import Foundation
import Observation
import UIKit
import Vision
import HopeCore

/// The adult check's fast first look (`AgeEstimate`): about 1 MB from his private `age-v1` release,
/// checked file by file and compiled on the phone like the upscaler. Faces come from Apple's Vision
/// (CPU/Neural Engine), each face's age from the small Core ML model on the CPU and Neural Engine,
/// never the GPU, so no big model loads. Only a clear answer is used; anything else goes to the
/// vision model (`ChatController.passesAdultGate`).
@MainActor
@Observable
final class AgeModel {
    static let shared = AgeModel()

    enum State: Equatable {
        case missing
        case working(String, Double)
        case ready
        case failed(String)
    }

    private(set) var state: State = .missing
    private var task: Task<Void, Never>?

    nonisolated static var folder: URL { Storage.directory.appending(path: "Models/Age", directoryHint: .isDirectory) }
    nonisolated static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: folder.appending(path: PrivateModelInstall.readyMarker).path)
    }

    init() { state = Self.isInstalled ? .ready : .missing }

    /// Once, on its own (a failure tries again next launch).
    func downloadOnceIfNeeded() {
        let key = "ageModelTried.\(AgeEstimate.tag)"
        guard !Self.isInstalled, task == nil, !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        download()
    }

    func download() {
        guard task == nil, !Self.isInstalled else { return }
        ModelsTokenSeed.seedKeychainIfNeeded()
        guard let token = PrivateModelToken.read() else {
            state = .failed("The private model token is missing from this build.")
            return
        }
        state = .working("Starting…", 0)
        task = Task { [weak self] in
            await self?.install(token: token)
            self?.task = nil
        }
    }

    private func install(token: String) async {
        let installer = PrivateModelInstaller(repo: PrivateReleases.repo, token: token)
        do {
            let assets = try await installer.assets(tag: AgeEstimate.tag)
            let manifest = try await installer.json(AgeEstimate.Manifest.self, asset: AgeEstimate.manifestAsset, in: assets)
            if let problem = manifest.problems.first { throw Failure(text: "The age model's list is wrong (\(problem)).") }
            let root = Self.folder.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            Storage.protectModel(root)
            let staging = root.appending(path: "staging-age", directoryHint: .isDirectory)
            let building = root.appending(path: "building-age", directoryHint: .isDirectory)
            for dir in [staging, building] {
                try? FileManager.default.removeItem(at: dir)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            for file in manifest.files {
                try Task.checkCancellation()
                state = .working("Downloading the age check…", 0)
                let target = (file.path.contains(".mlpackage/") ? staging : building).appending(path: file.path)
                try await installer.fetch(file, assets: assets, to: target) { _ in }
            }
            try await PrivateModelInstaller.compile(package: AgeEstimate.package, in: staging, to: building)
            try? FileManager.default.removeItem(at: staging)
            try Data().write(to: building.appending(path: PrivateModelInstall.readyMarker))
            try? FileManager.default.removeItem(at: Self.folder)
            try FileManager.default.moveItem(at: building, to: Self.folder)
            Storage.protectModel(Self.folder)
            state = .ready
            EngineLog.add("age check model ready")
        } catch is CancellationError {
            state = .missing
        } catch {
            UserDefaults.standard.removeObject(forKey: "ageModelTried.\(AgeEstimate.tag)")
            state = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        }
    }

    struct Failure: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    /// How many faces Apple Vision finds, or nil when Vision itself fails. Does not need the age
    /// model: the adult check uses this to tell a no-face crop from a missed reading.
    nonisolated static func faceCount(in image: CGImage) async -> Int? {
        let box = AgeImageBox(image)
        return await Task.detached(priority: .userInitiated) { () -> Int? in
            let request = VNDetectFaceRectanglesRequest()
            do {
                try VNImageRequestHandler(cgImage: box.image, options: [:]).perform([request])
                return request.results?.count ?? 0
            } catch {
                EngineLog.add("adult check: face count failed (\(error.localizedDescription))")
                return nil
            }
        }.value
    }

    /// Ages read on each face in the picture, or nil when the model isn't on the phone or anything fails
    /// (the caller then asks the vision model). Runs off the main thread.
    nonisolated static func ages(in image: CGImage) async -> [Int]? {
        guard isInstalled else { return nil }
        let folder = Self.folder
        let box = AgeImageBox(image)
        return await Task.detached(priority: .userInitiated) { () -> [Int]? in
            do {
                return try read(box.image, folder: folder)
            } catch {
                EngineLog.add("age check model: \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
                return nil
            }
        }.value
    }

    private nonisolated static func read(_ image: CGImage, folder: URL) throws -> [Int] {
        let request = VNDetectFaceRectanglesRequest()
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let faces = request.results ?? []
        guard !faces.isEmpty else { return [] }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        let compiled = folder.appending(path: AgeEstimate.package.replacingOccurrences(of: ".mlpackage", with: ".mlmodelc"))
        let model = try MLModel(contentsOf: compiled, configuration: config)
        let width = Double(image.width), height = Double(image.height)
        let source = CIImage(cgImage: image).clampedToExtent()
        let context = CIContext(options: [.useSoftwareRenderer: false])
        var ages: [Int] = []
        for face in faces {
            // Vision's box is normalized with the origin bottom left; the crop rule uses top left.
            let box = face.boundingBox
            let fw = box.width * width, fh = box.height * height
            let fx = box.minX * width, fyTop = (1 - box.maxY) * height
            let crop = AgeEstimate.crop(faceX: fx, y: fyTop, width: fw, height: fh)
            // Back to Core Image's bottom-left space.
            let rect = CGRect(x: crop.x, y: height - crop.y - crop.side, width: crop.side, height: crop.side)
            let scale = Double(AgeEstimate.side) / crop.side
            let patch = source.cropped(to: rect)
                .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let side = AgeEstimate.side
            guard let small = context.createCGImage(patch, from: CGRect(x: 0, y: 0, width: side, height: side)) else { continue }
            let input = try MLFeatureValue(cgImage: small, pixelsWide: side, pixelsHigh: side,
                                           pixelFormatType: kCVPixelFormatType_32BGRA, options: nil)
            let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: [AgeEstimate.inputName: input]))
            guard let values = output.featureValue(for: AgeEstimate.outputName)?.multiArrayValue, values.count >= 3 else { continue }
            ages.append(AgeEstimate.years(values[2].doubleValue))
        }
        return ages
    }
}

/// A CGImage handed across tasks (CGImage is immutable).
private final class AgeImageBox: @unchecked Sendable {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}
