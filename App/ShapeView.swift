import Foundation
import HopeCore

/// A folder the Stable Diffusion pipeline loads for a non-square shape: links to the square model's
/// shared parts (text encoders, tokenizer files) and to the shape pack's own UNet and VAE. Shared with
/// the CI image smoke test (symlinked into Tools/ImageSmoke), so both build it the same way.
enum ShapeView {
    /// Rebuilds `view` from `base` (the square model's compiled folder) and `pack` (the shape's
    /// compiled UNet and VAE). Nothing is copied; every entry is a symbolic link.
    static func build(base: URL, pack: URL, view: URL) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: view)
        try fm.createDirectory(at: view, withIntermediateDirectories: true)
        for name in try fm.contentsOfDirectory(atPath: base.path) where !name.hasPrefix(".") && !ShapePack.isReplaced(name) {
            try fm.createSymbolicLink(at: view.appending(path: name), withDestinationURL: base.appending(path: name))
        }
        for name in try fm.contentsOfDirectory(atPath: pack.path) where ShapePack.isReplaced(name) {
            try fm.createSymbolicLink(at: view.appending(path: name), withDestinationURL: pack.appending(path: name))
        }
    }

    /// True when every link in `view` still points at something.
    static func isIntact(_ view: URL) -> Bool {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: view.path), !names.isEmpty else { return false }
        return names.allSatisfy { name in
            let target = view.appending(path: name).resolvingSymlinksInPath()
            return fm.fileExists(atPath: target.path)
        } && names.contains { $0.hasPrefix("Unet") } && names.contains { $0.hasPrefix("VAEDecoder") }
    }
}
