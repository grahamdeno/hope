import Foundation

/// What a picture job is doing right now, in words, and when it counts as stuck (build 18).
/// Every image job (chat photo, captioned photo, comic cover or panel) shows this, so slow and
/// stuck can be told apart.
public enum PictureProgress {
    public enum Phase: Equatable, Sendable {
        /// Waiting for something else to let go of the models (named).
        case waiting(String)
        /// Waiting for a hot phone to cool before the photo model loads (`HeatPacing`).
        case cooling
        case loading
        case drawing(step: Int, of: Int)
        case finishing
        /// After the last step: the decoder turns the finished latents into the picture (build 30). It
        /// can load a shape pack's decoder for the first time, so it gets a longer limit of its own.
        case decoding
        /// The vision model checks the finished picture (build 30). It has its own time limit as well.
        case checking
        /// The face detail pass redraws the face with the model already loaded (2026-12-04). Each
        /// step is a change, so it's watched like drawing. A stall here never blames the photo model
        /// or a shape pack: the picture itself was already drawn.
        case detailing(step: Int, of: Int)
        /// The upscaler sharpens the finished photo, tile by tile, after the photo model was let go
        /// (2026-12-04). Never blames the photo model or a shape pack.
        case sharpening(tile: Int, of: Int)
    }

    /// Longest time with no change before it's called stuck.
    public static func limit(_ phase: Phase, firstLoad: Bool) -> TimeInterval {
        switch phase {
        case .waiting: 180
        case .cooling: HeatPacing.maxWait + 60
        case .loading: firstLoad ? 900 : 300
        case .drawing: 180
        case .finishing: 120
        case .decoding: firstLoad ? 900 : 480
        case .checking: 150
        // The redraw reloads the UNet from the prepared cache before its first step.
        case .detailing: 300
        // The first tile also loads the upscaler.
        case .sharpening: 120
        }
    }

    /// The step reached for a 0...1 fraction (1-based, never past the last).
    /// The phase a step fraction means: drawing, then decoding once the last step is done.
    public static func phase(fraction: Double, of total: Int) -> Phase {
        fraction >= 1 ? .decoding : .drawing(step: step(fraction: fraction, of: total), of: total)
    }

    /// A stall after the last step (decoding, or the old finishing phase) of a portrait or landscape
    /// picture is blamed on that shape pack, never on the photo model.
    public static func isAfterLastStep(_ phase: Phase?) -> Bool {
        switch phase {
        case .some(.decoding), .some(.finishing): true
        default: false
        }
    }

    public static func step(fraction: Double, of total: Int) -> Int {
        guard total > 0, fraction.isFinite else { return 0 }
        return min(total, max(1, Int((fraction * Double(total)).rounded())))
    }

    public static func text(_ phase: Phase, elapsed: TimeInterval, firstLoad: Bool) -> String {
        let clock = String(format: "%d:%02d", Int(elapsed) / 60, Int(elapsed) % 60)
        switch phase {
        case .waiting(let what): return "Waiting for \(what)… \(clock)"
        case .cooling: return "Waiting for the phone to cool down… \(clock)"
        case .loading:
            return "Loading picture model… \(clock)" + (firstLoad ? " (the first time can take several minutes)" : "")
        case .drawing(let step, let total): return "Drawing \(step)/\(total)"
        case .finishing: return "Finishing the picture…"
        case .decoding: return "Finishing the picture… \(clock)"
        case .checking: return "Checking the photo… \(clock)"
        case .detailing(let step, let total): return "Refining the face \(step)/\(total)"
        case .sharpening(let tile, let total): return "Sharpening the photo \(tile)/\(total)"
        }
    }

    /// Nil while it's fine; otherwise the reason it's stuck, for the error with Try again.
    public static func stalled(_ phase: Phase, since lastChange: Date, firstLoad: Bool, now: Date = Date()) -> String? {
        let limit = limit(phase, firstLoad: firstLoad)
        guard now.timeIntervalSince(lastChange) > limit else { return nil }
        let minutes = Int(limit / 60)
        switch phase {
        case .waiting(let what): return "it waited over \(minutes) minutes for \(what)"
        case .cooling: return "the phone stayed hot for over \(minutes) minutes"
        case .loading: return "the picture model didn't load in \(minutes) minutes"
        case .drawing(let step, let total): return "step \(step) of \(total) took over \(minutes) minutes"
        case .finishing: return "finishing took over \(minutes) minutes"
        case .decoding: return "finishing the picture took over \(minutes) minutes"
        case .checking: return "checking the photo took over \(minutes) minutes"
        case .detailing: return "refining the face took over \(minutes) minutes"
        case .sharpening: return "sharpening the photo took over \(minutes) minutes"
        }
    }
}
