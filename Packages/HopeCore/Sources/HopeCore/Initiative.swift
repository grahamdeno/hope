import Foundation

/// When she writes first: how many texts and photos a day, inside which hours.
public struct InitiativeSettings: Codable, Sendable, Equatable {
    public var enabled = true
    public var textsMin = 2
    public var textsMax = 4
    public var photosMin = 0
    public var photosMax = 1
    /// Hours of the day (0...24) she may write in; outside them is quiet.
    public var startHour = 8
    public var endHour = 22
    public init() {}

    /// Clamped to sane values (min <= max, a window of at least an hour).
    public var normalized: InitiativeSettings {
        var s = self
        s.textsMin = max(0, min(12, s.textsMin))
        s.textsMax = max(s.textsMin, min(12, s.textsMax))
        s.photosMin = max(0, min(6, s.photosMin))
        s.photosMax = max(s.photosMin, min(6, s.photosMax))
        s.startHour = max(0, min(23, s.startHour))
        s.endHour = max(s.startHour + 1, min(24, s.endHour))
        return s
    }
}

/// Plans random delivery times. Pure and seeded, so it's testable.
public enum InitiativePlanner {
    /// No two of her unprompted messages closer than this.
    public static let minimumGap: TimeInterval = 75 * 60
    /// Nothing unprompted within this long after he last wrote (they're talking, or just stopped).
    public static let afterHimGap: TimeInterval = 45 * 60

    public enum Kind: String, Codable, Sendable { case text, photo }

    public struct Slot: Equatable, Sendable {
        public let date: Date
        public let kind: Kind
    }

    /// Times for one day (`day` is any moment in it), avoiding `taken` times and the quiet hours.
    /// Times already past `now` are skipped.
    public static func plan(day: Date, now: Date, settings: InitiativeSettings, taken: [Date], lastFromHim: Date?,
                            calendar: Calendar = .current, random: inout some RandomNumberGenerator) -> [Slot] {
        let s = settings.normalized
        guard s.enabled else { return [] }
        let startOfDay = calendar.startOfDay(for: day)
        guard let windowStart = calendar.date(byAdding: .hour, value: s.startHour, to: startOfDay),
              let windowEnd = calendar.date(byAdding: .hour, value: s.endHour, to: startOfDay) else { return [] }
        let texts = Int.random(in: s.textsMin...s.textsMax, using: &random)
        let photos = Int.random(in: s.photosMin...s.photosMax, using: &random)
        var kinds = Array(repeating: Kind.text, count: texts) + Array(repeating: Kind.photo, count: photos)
        kinds.shuffle(using: &random)
        var chosen = taken
        var slots: [Slot] = []
        let earliest = max(windowStart, now.addingTimeInterval(10 * 60))
        guard earliest < windowEnd else { return [] }
        for kind in kinds {
            for _ in 0..<40 {
                let t = Date(timeIntervalSince1970: Double.random(in: earliest.timeIntervalSince1970..<windowEnd.timeIntervalSince1970, using: &random))
                if chosen.contains(where: { abs($0.timeIntervalSince(t)) < minimumGap }) { continue }
                if let lastFromHim, t > lastFromHim, t.timeIntervalSince(lastFromHim) < afterHimGap { continue }
                chosen.append(t)
                slots.append(Slot(date: t, kind: kind))
                break
            }
        }
        return slots.sorted { $0.date < $1.date }
    }

    /// The instruction for a message she sends first. `gap` is how long since he last wrote.
    public static func textInstruction(deliverAt: String, gap: String?, userName: String) -> String {
        var text = "Write one short text you send \(userName) first, unprompted, at \(deliverAt). "
        if let gap { text += "He hasn't written for \(gap); you may notice that, lightly, without guilt-tripping him. " }
        text += "Make it fit the time of day and what's been going on between you. Reply with the text only."
        return text
    }

    public static func photoCaptionInstruction(scene: String, deliverAt: String, userName: String) -> String {
        """
        You're sending \(userName) a photo of yourself first, unprompted, at \(deliverAt). The photo shows: \(scene). \
        Write the short text that goes with it, in your voice. Reply with the text only.
        """
    }
}

/// Hearts: what he loved and what he threw away, turned into gentle nudges for future photos.
public enum HeartBias {
    /// Her character model's own words (trigger, trained look, age, the reference style) are never a nudge:
    /// a deleted photo carried them too, and as a negative they fought her look ("brown eyes" gave grey ones).
    static let herOwnLook: Set<String> = Set(pieces([CharacterModel.look, CharacterModel.trigger, CharacterModel.ageTag,
                                                     ImagePrompt.referenceStyle].joined(separator: ", ")))

    /// Comma pieces of a prompt, normalized.
    static func pieces(_ prompt: String) -> [String] {
        prompt.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Pieces that appear in at least two hearted prompts and aren't already in the new prompt
    /// (and aren't the fixed adult or framing words), most common first.
    public static func favored(hearted: [String], excluding current: String, limit: Int = 4) -> [String] {
        let fixed = Set(pieces(ImagePrompt.adultPrefix + ", " + ImagePrompt.illustratedAdultTags)).union(DirectorSheet.fixedTags).union(herOwnLook)
        let present = Set(pieces(current))
        var counts: [String: Int] = [:]
        for prompt in hearted { for piece in Set(pieces(prompt)) { counts[piece, default: 0] += 1 } }
        return counts
            .filter { $0.value >= 2 && !present.contains($0.key) && !fixed.contains($0.key) && !isFraming($0.key) && !DirectorSheet.isDirectorTag($0.key) && !ImagePrompt.isFragment($0.key) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit)
            .map(\.key)
    }

    /// Soft negatives: pieces that showed up in at least two photos he deleted or redid and never in a
    /// hearted one or the new request.
    public static func disfavored(rejected: [String], hearted: [String], current: String, limit: Int = 3) -> [String] {
        let loved = Set(hearted.flatMap(pieces))
        let present = Set(pieces(current))
        // The director sheet's own tags (who is in the frame, the adult marker, placement) are never
        // turned into a nudge either way.
        let fixed = Set(pieces(ImagePrompt.adultPrefix + ", " + ImagePrompt.illustratedAdultTags + ", " + ImagePrompt.illustratedStyle + ", " + ImagePrompt.photoStyle + ", " + ImagePrompt.painterlyStyle))
            .union(DirectorSheet.fixedTags).union(herOwnLook)
        var counts: [String: Int] = [:]
        for prompt in rejected { for piece in Set(pieces(prompt)) { counts[piece, default: 0] += 1 } }
        return counts
            .filter { $0.value >= 2 && !loved.contains($0.key) && !present.contains($0.key) && !fixed.contains($0.key) && !isFraming($0.key) && !DirectorSheet.isDirectorTag($0.key) && !ImagePrompt.isFragment($0.key) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit)
            .map(\.key)
    }

    static func isFraming(_ piece: String) -> Bool {
        piece.range(of: "\\b(shot|close-up|closeup|frame|framing|full body|waist up|upper body|head to toe|in focus|angle|view)\\b", options: .regularExpression) != nil
    }
}

/// Everything a photo was made with, kept with it so a hearted photo can be made again or varied.
public struct PhotoRecipe: Codable, Sendable, Equatable {
    public var prompt: String
    public var negative: String
    public var scene: String
    public var request: String
    public var framing: String
    public var seed: UInt32
    public var model: String
    public var steps: Int
    public var guidance: Float
    public var size: Int
    public var roomID: UUID?

    public init(prompt: String, negative: String, scene: String, request: String, framing: String, seed: UInt32,
                model: String, steps: Int, guidance: Float, size: Int, roomID: UUID? = nil) {
        self.prompt = prompt
        self.negative = negative
        self.scene = scene
        self.request = request
        self.framing = framing
        self.seed = seed
        self.model = model
        self.steps = steps
        self.guidance = guidance
        self.size = size
        self.roomID = roomID
    }
}

/// Picks what a photo she sends first shows: mostly a variation of one he hearted (its framing,
/// pose, setting and outfit as he asked for them, with a new seed), else one of his recent requests.
public enum SurprisePhoto {
    public struct Choice: Equatable, Sendable {
        public let scene: String
        public let request: String
        public let seed: UInt32
    }

    public static func pick(hearted: [PhotoRecipe], recent: [(scene: String, request: String)], styleWords: String,
                            random: inout some RandomNumberGenerator) -> Choice {
        let style = styleWords.trimmingCharacters(in: .whitespacesAndNewlines)
        func with(_ request: String) -> String {
            style.isEmpty ? request : [request, style].filter { !$0.isEmpty }.joined(separator: ", ")
        }
        let seed = UInt32.random(in: 1...UInt32.max, using: &random)
        // Hearted photos first (about four times in five when there are any), recent requests otherwise.
        if !hearted.isEmpty, recent.isEmpty || Int.random(in: 0..<5, using: &random) < 4 {
            let base = hearted.randomElement(using: &random)!
            // Vary it: about half the time the setting comes from another hearted photo, so pose and
            // outfit from one meet the place of another; the new seed varies the rest.
            var scene = base.scene
            let others = hearted.filter { $0.scene != base.scene && !$0.scene.isEmpty }
            if !others.isEmpty, Bool.random(using: &random) { scene = others.randomElement(using: &random)!.scene }
            return Choice(scene: scene, request: with(base.request), seed: seed)
        }
        if let base = recent.randomElement(using: &random) {
            return Choice(scene: base.scene, request: with(base.request), seed: seed)
        }
        return Choice(scene: "a candid photo of herself at home", request: with(""), seed: seed)
    }
}
