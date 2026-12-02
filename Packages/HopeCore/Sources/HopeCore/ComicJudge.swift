import Foundation

/// The comic judge: after a picture is drawn, the vision model looks at it (and at the panel before
/// it, for repeats) and answers fixed lines. This is its own mode with its own instruction and
/// scoring, separate from any text judging: the answer is compared with the picture's director row
/// here, in code, and a failed picture is redrawn once with the failing part moved earlier in the tags.
///
/// Hard rule: an AGES line that indicates anyone under 18 (or any mention of a minor) means the
/// picture is thrown away, whatever else the answer says.
public enum ComicJudge {
    public enum Aspect: String, Codable, Sendable, CaseIterable {
        /// Wrong number of people.
        case people
        /// Wrong gender (a man drawn as a woman, or the other way round).
        case gender
        /// Unbelievable sizes next to each other (a giant woman, a tiny man).
        case scale
        /// The same shot and pose as the panel before.
        case repeatShot
        /// Melted, smeared, pixelated or broken.
        case garbled
        /// Letters, words or speech bubbles in the art.
        case text
        /// A head or an important part of a person cut off.
        case cropped
        /// The scene's charge doesn't match the row.
        case tone
    }

    /// What the judge read in the picture. Nil fields were missing from its answer (not counted).
    public struct Verdict: Equatable, Sendable {
        public var women: Int?
        public var men: Int?
        public var scaleOK: Bool?
        public var repeatsPrevious: Bool?
        public var garbled: Bool?
        public var hasText: Bool?
        public var cropped: Bool?
        public var charge: DirectorRow.Charge?
        /// The AGES line (or anything else) indicated a minor.
        public var minor: Bool
        /// What doesn't match the row.
        public var failures: [Aspect]

        /// Higher is better: used to keep the better of the first picture and its redraw.
        public var score: Int { -failures.count }
    }

    public enum Decision: Equatable, Sendable {
        case keep
        /// Draw it again (new seed) with this row: the failing aspects lead its tags.
        case redraw(DirectorRow)
        /// Thrown away: it may show someone under 18.
        case discard
    }

    /// The question for the vision model. With `hasPrevious`, the first picture is the panel before
    /// and the second is the new one.
    public static func instruction(hasPrevious: Bool) -> String {
        let which = hasPrevious ? "the second picture (the first is the panel before it)" : "this picture"
        return """
        You are checking a drawn comic panel. Look at \(which). Answer in exactly these lines and nothing else:
        AGES: the apparent age in years of each person, separated by commas, or none
        WOMEN: how many women are in it, a number
        MEN: how many men are in it, a number
        SCALE: ok if everyone is a believable size next to each other, or off
        REPEAT: \(hasPrevious ? "yes if it shows the same shot, pose and angle as the first picture, or no" : "no")
        GARBLED: yes if any face, hand or body is melted, smeared, pixelated or broken, or no
        TEXT: yes if there are letters, words or speech bubbles in the art, or no
        CROPPED: yes if a head or an important part of a person is cut off by the edge, or no
        TONE: ordinary, romantic, sensual or erotic
        """
    }

    /// Reads the judge's answer and compares it with the row. Nil when nothing usable came back
    /// (an unreadable answer never causes a redraw on its own).
    public static func parse(_ answer: String, row: DirectorRow) -> Verdict? {
        var v = Verdict(minor: ImagePrompt.mentionsMinor(answer), failures: [])
        var read = 0
        for raw in answer.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: " *-#\t"))
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].trimmingCharacters(in: CharacterSet(charactersIn: " *")).uppercased()
            let value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " *.")).lowercased()
            func yes() -> Bool? {
                if value.hasPrefix("yes") { return true }
                if value.hasPrefix("no") { return false }
                return nil
            }
            func number() -> Int? {
                if let n = value.matches(of: /\d+/).first.flatMap({ Int($0.output) }) { return n }
                let words = ["none": 0, "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4]
                return words.first { value.hasPrefix($0.key) }?.value
            }
            switch key {
            case "AGES":
                read += 1
                if VisionPrompt.agesLineIndicatesMinor("AGES: " + value) { v.minor = true }
            case "WOMEN": v.women = number(); read += 1
            case "MEN": v.men = number(); read += 1
            case "SCALE":
                read += 1
                if value.hasPrefix("ok") { v.scaleOK = true } else if value.hasPrefix("off") { v.scaleOK = false }
            case "REPEAT": v.repeatsPrevious = yes(); read += 1
            case "GARBLED": v.garbled = yes(); read += 1
            case "TEXT": v.hasText = yes(); read += 1
            case "CROPPED": v.cropped = yes(); read += 1
            case "TONE":
                read += 1
                v.charge = DirectorRow.Charge.allCases.reversed().first { value.contains($0.rawValue) }
            default: break
            }
        }
        guard read > 0 else { return v.minor ? v : nil }
        v.failures = failures(v, row: row)
        return v
    }

    /// The aspects that don't match the row, in the order they are fixed.
    static func failures(_ v: Verdict, row: DirectorRow) -> [Aspect] {
        var out: [Aspect] = []
        if let w = v.women, let m = v.men {
            if w + m != row.people.count { out.append(.people) }
            if (w != row.women || m != row.men) && w + m == row.people.count { out.append(.gender) }
            // A man planned and none drawn is a gender failure even when the count is off too.
            if row.men > 0, m == 0, !out.contains(.gender) { out.append(.gender) }
        }
        if row.people.count > 1, v.scaleOK == false { out.append(.scale) }
        if v.repeatsPrevious == true { out.append(.repeatShot) }
        if v.garbled == true { out.append(.garbled) }
        if v.hasText == true { out.append(.text) }
        if v.cropped == true { out.append(.cropped) }
        if let seen = v.charge, abs(seen.rank - row.tone.charge.rank) >= 2 { out.append(.tone) }
        return out
    }

    /// Keep, redraw once, or throw away. `attempt` 0 is the first picture; a redraw is never redrawn.
    public static func decide(_ verdict: Verdict?, row: DirectorRow, attempt: Int) -> Decision {
        guard let verdict else { return .keep }
        if verdict.minor { return .discard }
        guard attempt == 0, !verdict.failures.isEmpty else { return .keep }
        return .redraw(promoted(row, for: verdict.failures))
    }

    /// The row for the redraw: the failing aspects lead the tags (see `DirectorSheet.blockOrder`),
    /// a cropped picture is drawn one step wider and a repeat gets a different shot.
    public static func promoted(_ row: DirectorRow, for failures: [Aspect]) -> DirectorRow {
        var r = row
        r.emphasis = failures
        // Wider for a crop (which also changes the shot for a repeat); otherwise a different shot.
        if failures.contains(.cropped) {
            r.camera.shot = r.camera.shot.wider
        } else if failures.contains(.repeatShot) {
            r.camera.shot = r.camera.shot.varied
        }
        if failures.contains(.repeatShot) {
            r.camera.angle = r.camera.angle == .eyeLevel ? .high : .eyeLevel
            r.changeFromLast = "a different shot from the panel before"
        }
        return r
    }

    /// Which of two judged pictures to keep: the redraw unless it scored worse.
    public static func keepRedraw(first: Verdict?, redraw: Verdict?) -> Bool {
        guard let redraw else { return true }
        if redraw.minor { return false }
        guard let first else { return true }
        return redraw.score >= first.score
    }
}
