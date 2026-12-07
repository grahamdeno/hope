import Foundation

/// A moving clip of one photo (his request: longer, smoother motion of her own, and short looping
/// moments in the poses he asks for). Her photo model redraws the photo a few times, image to image
/// at low strength, each keyframe one step of the pose he typed; the keyframes are played forward
/// and back (so the loop never jumps) with in-between frames along the optical flow. Every keyframe,
/// and the photo it starts from, goes through the adult check before anything is written.
///
/// Phone cost: one photo-model warm-up (5 to 7 minutes when it isn't loaded), then each keyframe is
/// a short image-to-image pass (about 40 percent of a photo's steps); the in-betweens are Vision
/// optical flow and plain arithmetic, no model.
public enum MotionClip {
    /// Keyframes drawn by the photo model (the photo itself is one more, the first and the last).
    public static let drawnKeyframes = 5
    /// Image-to-image strength for the first and the last drawn keyframe: the pose grows step by step.
    public static let lowStrength: Float = 0.28
    public static let highStrength: Float = 0.42
    /// In-between frames per pair of keyframes.
    public static let inBetweens = 5
    /// Seconds per frame of the finished clip (about 12 frames a second).
    public static let frameDelay = 0.08

    /// Steps used when he names no pose: small, neutral movements that keep her where she is.
    public static let restingBeats = ["looking at the camera", "head tilted slightly", "soft smile",
                                      "glancing to the side", "hair moving slightly"]

    // MARK: Keyframes

    /// One pose step per drawn keyframe. His words are split at commas, semicolons, new lines and
    /// "then"; fewer steps than keyframes are spread out (each held over neighbouring keyframes),
    /// more are thinned evenly. No words: the resting beats.
    public static func beats(_ pose: String, count: Int = drawnKeyframes) -> [String] {
        guard count > 0 else { return [] }
        var text = " " + pose.lowercased() + " "
        for joiner in [" and then ", " then ", " after that "] { text = text.replacingOccurrences(of: joiner, with: ",") }
        let steps = text.split(whereSeparator: { ",;\n".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) }
            .filter { !$0.isEmpty }
        let source = steps.isEmpty ? restingBeats : steps
        return (0..<count).map { i in source[min(source.count - 1, i * source.count / count)] }
    }

    /// Strength for drawn keyframe `index` of `count`: low for the first, rising to high for the last.
    public static func strength(index: Int, count: Int = drawnKeyframes) -> Float {
        guard count > 1 else { return lowStrength }
        let t = Float(min(max(index, 0), count - 1)) / Float(count - 1)
        return lowStrength + (highStrength - lowStrength) * t
    }

    /// Keyframe order for the loop: forward, then back without repeating the ends
    /// (0 1 2 3 2 1, and the loop closes on 0), so the clip never jumps.
    public static func pingPong(count: Int) -> [Int] {
        guard count > 2 else { return Array(0..<max(0, count)) }
        return Array(0..<count) + Array((1...(count - 2)).reversed())
    }

    /// The photo's prompt with one pose step put right after its opening (the adult marker and who is
    /// in the frame stay first; the step lands well inside the 77-token window instead of at the end,
    /// where it would be cut).
    public static func prompt(_ base: String, beat: String) -> String {
        let step = beat.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !step.isEmpty else { return base }
        var parts = base.components(separatedBy: ", ")
        let opening = parts.firstIndex { $0.lowercased().contains("adult") }.map { $0 + 1 } ?? min(3, parts.count)
        parts.insert(step, at: min(opening, parts.count))
        return parts.joined(separator: ", ")
    }

    /// Frames in the finished clip for `keyframes` (the photo included), forward and back.
    public static func frameCount(keyframes: Int, inBetweens: Int = inBetweens) -> Int {
        let pairs = pingPong(count: keyframes).count
        return keyframes < 2 ? keyframes : pairs * (inBetweens + 1)
    }

    /// Length of one loop in seconds.
    public static func seconds(keyframes: Int = drawnKeyframes + 1) -> Double {
        Double(frameCount(keyframes: keyframes)) * frameDelay
    }

    /// Rough minutes on his phone: the warm-up when the photo model isn't loaded, then the keyframes,
    /// the adult check and the in-betweens. A range, because heat pauses add time.
    public static func estimateMinutes(warm: Bool, drawn: Int = drawnKeyframes) -> ClosedRange<Int> {
        let low = (warm ? 0 : 5) + Int((Double(drawn) * 0.5).rounded(.up)) + 1
        let high = (warm ? 0 : 7) + drawn + 2
        return low...high
    }

    /// The note under her reply while it waits and draws.
    public static func startNote(warm: Bool) -> String {
        let range = estimateMinutes(warm: warm)
        return "A moving clip of that photo is next, about \(range.lowerBound) to \(range.upperBound) minutes."
    }

    // MARK: The typed ask

    /// The pose in a typed GIF ask ("make it move: she turns and smiles", "animate this so you
    /// stretch"), or nil when the ask names no movement (then it's a plain GIF).
    public static func pose(fromAsk text: String) -> String? {
        let lower = text.lowercased()
        var rest: String
        if let colon = lower.firstIndex(of: ":") {
            rest = String(lower[lower.index(after: colon)...])
        } else {
            rest = " " + lower.replacingOccurrences(of: "[^a-z0-9' ,]", with: " ", options: .regularExpression) + " "
            let filler = ["turn this into a gif", "turn it into a gif", "turn that into a gif", "make it a gif", "make this a gif",
                          "make that a gif", "make it move", "make this move", "make that move", "into a gif", "into a clip",
                          "gif it", "can you", "could you", "would you", "please", "animate", "animated", "a looping gif",
                          "a gif", "a clip", "gif", "clip", "this", "that", "photo", "picture", "pic"]
            for phrase in filler { rest = rest.replacingOccurrences(of: " \(phrase) ", with: " ") }
            // A second pass for words the first one left touching ("this this").
            for phrase in filler { rest = rest.replacingOccurrences(of: " \(phrase) ", with: " ") }
            rest = rest.trimmingCharacters(in: .whitespaces)
            for lead in ["so that ", "so ", "where ", "with ", "while ", "and ", "of you ", "of her ", "it ", "to "] where rest.hasPrefix(lead) {
                rest = String(rest.dropFirst(lead.count))
            }
        }
        rest = rest.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let words = rest.split(separator: " ").filter { !$0.isEmpty }
        return words.count >= 2 ? words.joined(separator: " ") : nil
    }

    // MARK: Kept on the phone only

    private static let posesKey = "motionClipPoses"

    /// The pose for her reply that will hold the clip (kept until it's made, so a retry or a resume
    /// after a pause draws the same thing). On the phone only, never in the repo.
    public static func savePose(_ pose: String, for id: UUID, defaults: UserDefaults = .standard) {
        var all = defaults.dictionary(forKey: posesKey) as? [String: String] ?? [:]
        all[id.uuidString] = pose
        defaults.set(all, forKey: posesKey)
    }

    /// Nil when that reply isn't a clip.
    public static func pose(for id: UUID, defaults: UserDefaults = .standard) -> String? {
        (defaults.dictionary(forKey: posesKey) as? [String: String])?[id.uuidString]
    }

    public static func clearPose(for id: UUID, defaults: UserDefaults = .standard) {
        var all = defaults.dictionary(forKey: posesKey) as? [String: String] ?? [:]
        all[id.uuidString] = nil
        defaults.set(all, forKey: posesKey)
    }

    // MARK: The adult check on keyframes

    /// What the adult check left. The clip needs the photo itself (keyframe 0) and at least one drawn
    /// keyframe; a photo that reads too young stops the whole clip.
    public enum Outcome: Equatable, Sendable {
        case keep([Int])
        case stop
    }

    /// `passed[i]` is the check's answer for keyframe i (0 is the photo it starts from).
    public static func afterCheck(_ passed: [Bool]) -> Outcome {
        guard passed.first == true else { return .stop }
        let kept = passed.indices.filter { passed[$0] }
        return kept.count >= 2 ? .keep(kept) : .stop
    }
}
