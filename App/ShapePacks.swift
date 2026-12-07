import Foundation
import Observation
import UIKit
import HopeCore

/// Portrait and landscape photos. Each shape is a "shape pack" (a UNet and VAE converted for that
/// latent shape) for the photo model in use, from the private release `PrivateReleases.shapesTag`,
/// checked file by file against `shapes.json`, compiled on the phone and kept next to the model.
@MainActor
@Observable
final class ShapePackStore {
    enum State: Equatable {
        case missing
        case working(String, Double)
        case ready
        case failed(String)
    }

    /// What he picked in Settings: automatic (by framing and his words) or one fixed shape.
    enum Preference: String, CaseIterable, Identifiable {
        case automatic, square, portrait, landscape
        var id: String { rawValue }
        var label: String {
            switch self {
            case .automatic: "Automatic"
            case .square: "Square"
            case .portrait: "Portrait"
            case .landscape: "Landscape"
            }
        }
    }

    private(set) var states: [String: State] = [:]

    /// Which packs have finished a picture, and which stalled after the last step (build 30).
    private(set) var health: ShapeHealth = ShapeHealth.decode(UserDefaults.standard.data(forKey: ShapePackStore.healthKey)) {
        didSet { UserDefaults.standard.set(health.encoded(), forKey: Self.healthKey) }
    }
    nonisolated static let healthKey = "shapePackHealth"

    /// A picture finished with this pack: Automatic may use it from now on.
    func pictureFinished(_ kind: ImageModelSpec.Kind, _ shape: ImageShape) {
        guard shape != .square, health.state(kind, shape) != .proven else { return }
        health.succeeded(kind, shape)
    }

    /// A picture with this pack stalled after its last step: photos with this shape and kind fall back
    /// to square until Try again in Settings. Nothing is deleted and the photo model is not changed.
    func pictureStalledFinishing(_ kind: ImageModelSpec.Kind, _ shape: ImageShape) {
        guard shape != .square else { return }
        health.stalled(kind, shape)
    }

    /// Settings > Photo shape > Try again.
    func tryPackAgain(_ kind: ImageModelSpec.Kind, _ shape: ImageShape) { health.reset(kind, shape) }
    private var task: Task<Void, Never>?

    var preference: Preference {
        didSet { UserDefaults.standard.set(preference.rawValue, forKey: "photoShape") }
    }

    init() {
        preference = UserDefaults.standard.string(forKey: "photoShape").flatMap(Preference.init(rawValue:)) ?? .automatic
        for kind in ImageModelSpec.Kind.allCases {
            for shape in [ImageShape.portrait, .landscape] where Self.isInstalled(kind, shape) { states[Self.key(kind, shape)] = .ready }
        }
    }

    nonisolated static func key(_ kind: ImageModelSpec.Kind, _ shape: ImageShape) -> String { kind.rawValue + "-" + shape.rawValue }

    nonisolated static var root: URL {
        Storage.directory.appending(path: "Models/Image/shapes", directoryHint: .isDirectory)
    }
    nonisolated static func packFolder(_ kind: ImageModelSpec.Kind, _ shape: ImageShape) -> URL {
        root.appending(path: key(kind, shape), directoryHint: .isDirectory)
    }
    nonisolated static func viewFolder(_ kind: ImageModelSpec.Kind, _ shape: ImageShape) -> URL {
        root.appending(path: "view-" + key(kind, shape), directoryHint: .isDirectory)
    }
    nonisolated static func isInstalled(_ kind: ImageModelSpec.Kind, _ shape: ImageShape) -> Bool {
        FileManager.default.fileExists(atPath: packFolder(kind, shape).appending(path: PrivateModelInstall.readyMarker).path)
    }

    /// Which release an installed pack came from. Packs installed before this was written are shapes-v1.
    nonisolated static let releaseMarker = ".release"
    nonisolated static func installedRelease(_ kind: ImageModelSpec.Kind, _ shape: ImageShape) -> String {
        let file = packFolder(kind, shape).appending(path: releaseMarker)
        let text = (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (text?.isEmpty == false ? text : nil) ?? PrivateReleases.shapesTag
    }
    /// Installed from the release this build expects for `kind`. An older pack keeps drawing until
    /// its replacement has been downloaded and prepared, then it is swapped in.
    nonisolated static func isCurrent(_ kind: ImageModelSpec.Kind, _ shape: ImageShape) -> Bool {
        isInstalled(kind, shape) && installedRelease(kind, shape) == PrivateReleases.shapesTag(for: kind)
    }
    /// Installed packs for `kind` that a newer release replaces.
    nonisolated static func needsUpdate(_ kind: ImageModelSpec.Kind) -> Bool {
        [ImageShape.portrait, .landscape].contains { isInstalled(kind, $0) && !isCurrent(kind, $0) }
    }

    func state(_ kind: ImageModelSpec.Kind, _ shape: ImageShape) -> State { states[Self.key(kind, shape)] ?? .missing }

    /// The shapes that can be drawn with `kind` right now (square always).
    func available(_ kind: ImageModelSpec.Kind, baseFolder: URL) -> [ImageShape] {
        [.square] + [ImageShape.portrait, .landscape].filter { folder(kind, $0, baseFolder: baseFolder) != nil }
    }

    /// The shapes that may be drawn with `kind` (build 30): installed, and not set aside after a stall
    /// while finishing. Square always.
    func usable(_ kind: ImageModelSpec.Kind, baseFolder: URL) -> [ImageShape] {
        available(kind, baseFolder: baseFolder).filter { health.state(kind, $0) != .stalled }
    }

    /// The folder to load for `shape`: the square model itself, or a view over its shared parts and the
    /// shape pack. Nil when the pack isn't installed.
    func folder(_ kind: ImageModelSpec.Kind, _ shape: ImageShape, baseFolder: URL) -> URL? {
        if shape == .square { return baseFolder }
        guard Self.isInstalled(kind, shape) else { return nil }
        let view = Self.viewFolder(kind, shape)
        if ShapeView.isIntact(view) { return view }
        do {
            try ShapeView.build(base: baseFolder, pack: Self.packFolder(kind, shape), view: view)
            return ShapeView.isIntact(view) ? view : nil
        } catch {
            return nil
        }
    }

    /// The shape for a photo: his fixed pick, or the automatic one, falling back to square when that
    /// shape isn't installed. Build 30: Automatic uses a pack only after it has finished one picture
    /// for this kind (his own words or a fixed pick may try an untested one), and a pack that stalled
    /// after its last step is not used until Try again (see ShapeHealth).
    func shape(kind: ImageModelSpec.Kind, request: String?, scene: String, framing: ImagePrompt.Framing, available: [ImageShape]) -> ImageShape {
        let asked = ImageShape.asked(in: request)
        let wanted: ImageShape
        let explicit: Bool
        switch preference {
        case .automatic:
            wanted = asked ?? ImageShape.automatic(request: request, scene: scene, framing: framing, photoReal: kind == .character)
            explicit = asked != nil
        case .square:
            wanted = asked ?? .square
            explicit = asked != nil
        case .portrait:
            wanted = asked ?? .portrait
            explicit = true
        case .landscape:
            wanted = asked ?? .landscape
            explicit = true
        }
        return health.pick(wanted, explicit: explicit, kind: kind, available: available)
    }

    /// Downloads and installs the portrait and landscape packs for `kind` (skipping any already in).
    func install(_ kind: ImageModelSpec.Kind) {
        guard task == nil else { return }
        ModelsTokenSeed.seedKeychainIfNeeded()
        guard let token = PrivateModelToken.read() else {
            for shape in [ImageShape.portrait, .landscape] { states[Self.key(kind, shape)] = .failed("The private model token is missing from this build.") }
            return
        }
        task = Task { [weak self] in
            await self?.run(kind, token: token)
            self?.task = nil
        }
    }

    var isWorking: Bool { task != nil }

    /// A pack not published yet (or a failed list) is looked for again on the next launch, not given up on.
    nonisolated static func tryAgainNextLaunch(_ kind: ImageModelSpec.Kind) {
        UserDefaults.standard.removeObject(forKey: "shapePacksTried.\(kind.rawValue)")
        UserDefaults.standard.removeObject(forKey: "shapePacksUpdate.\(kind.rawValue).\(PrivateReleases.shapesTag(for: kind))")
    }

    func cancel() { task?.cancel() }

    func remove(_ kind: ImageModelSpec.Kind) {
        task?.cancel()
        for shape in [ImageShape.portrait, .landscape] {
            try? FileManager.default.removeItem(at: Self.packFolder(kind, shape))
            try? FileManager.default.removeItem(at: Self.viewFolder(kind, shape))
            states[Self.key(kind, shape)] = .missing
        }
    }

    private func run(_ kind: ImageModelSpec.Kind, token: String) async {
        let installer = PrivateModelInstaller(repo: PrivateReleases.repo, token: token)
        let background = UIApplication.shared.beginBackgroundTask(withName: "shape-packs") {}
        defer { UIApplication.shared.endBackgroundTask(background) }
        let manifest: ShapePackManifest
        let assets: [PrivateModelInstaller.Asset]
        do {
            assets = try await installer.assets(tag: PrivateReleases.shapesTag(for: kind))
            manifest = try await installer.json(ShapePackManifest.self, asset: PrivateReleases.shapesManifest, in: assets)
        } catch {
            for shape in [ImageShape.portrait, .landscape] { states[Self.key(kind, shape)] = .failed(error.localizedDescription) }
            Self.tryAgainNextLaunch(kind)
            return
        }
        for shape in [ImageShape.portrait, .landscape] {
            let key = Self.key(kind, shape)
            if Self.isCurrent(kind, shape) { states[key] = .ready; continue }
            guard let pack = manifest.pack(kind, shape) else {
                states[key] = .failed("No \(shape.label.lowercased()) pack for this photo model yet.")
                Self.tryAgainNextLaunch(kind)
                continue
            }
            do {
                try await install(pack, kind: kind, shape: shape, assets: assets, installer: installer)
                states[key] = .ready
            } catch is CancellationError {
                states[key] = .missing
                return
            } catch {
                states[key] = .failed(error.localizedDescription)
            }
        }
    }

    private func install(_ pack: ShapePack, kind: ImageModelSpec.Kind, shape: ImageShape,
                         assets: [PrivateModelInstaller.Asset], installer: PrivateModelInstaller) async throws {
        let key = Self.key(kind, shape)
        try FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
        Storage.protectModel(Self.root)
        let staging = Self.root.appending(path: "staging-" + key, directoryHint: .isDirectory)
        let building = Self.root.appending(path: "building-" + key, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: building)
        try FileManager.default.createDirectory(at: building, withIntermediateDirectories: true)
        // Downloaded packages and their compiled copies are on disk together, plus a margin.
        guard PrivateModelInstaller.freeSpace >= pack.totalBytes * 2 + (1 << 30) else {
            throw ShapeSpaceError(need: pack.totalBytes * 2 + (1 << 30))
        }
        let total = Double(max(1, pack.totalBytes))
        var done: Int64 = 0
        for file in pack.files {
            try Task.checkCancellation()
            let base = done
            states[key] = .working("Downloading the \(shape.label.lowercased()) pack…", Double(base) / total)
            let target = (file.path.contains(".mlpackage/") ? staging : building).appending(path: file.path)
            try await installer.fetch(file, assets: assets, to: target) { [weak self] written in
                Task { @MainActor [weak self] in
                    self?.states[key] = .working("Downloading the \(shape.label.lowercased()) pack…", Double(base + written) / total)
                }
            }
            done += file.size
        }
        let packages = pack.parts.filter { $0.hasSuffix(".mlpackage") }
        for (index, package) in packages.enumerated() {
            try Task.checkCancellation()
            states[key] = .working("Preparing the \(shape.label.lowercased()) pack for this phone (\(index + 1) of \(packages.count))…", 1)
            try await PrivateModelInstaller.compile(package: package, in: staging, to: building)
        }
        try? FileManager.default.removeItem(at: staging)
        try Data(PrivateReleases.shapesTag(for: kind).utf8).write(to: building.appending(path: Self.releaseMarker))
        try Data().write(to: building.appending(path: PrivateModelInstall.readyMarker))
        // Replacing an older pack: never while a picture may be drawing from it.
        if Self.isInstalled(kind, shape) {
            states[key] = .working("Waiting for the picture model to be free…", 1)
            while ImageEngine.shared.activity.isBusy || ImageEngine.shared.activity.isUnloading {
                try await Task.sleep(for: .seconds(2))
            }
        }
        let final = Self.packFolder(kind, shape)
        try? FileManager.default.removeItem(at: final)
        try FileManager.default.moveItem(at: building, to: final)
        try? FileManager.default.removeItem(at: Self.viewFolder(kind, shape))
        Storage.protectModel(final)
    }
}

struct ShapeSpaceError: LocalizedError {
    let need: Int64
    var errorDescription: String? {
        "Not enough free space: this needs about \(ByteCountFormatter.string(fromByteCount: need, countStyle: .file)) free."
    }
}
