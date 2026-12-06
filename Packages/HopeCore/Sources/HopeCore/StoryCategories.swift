import Foundation

/// Story categories he defines once on the phone and reuses: who she is in that mode, the words
/// that set it, the arc it follows, and the settings, ends and beats it offers. Nothing here ships
/// with sample text: every field is typed by him in the app.
///
/// A category's text goes to the story writer as a separate brief and does not count against his
/// 300 words. `PromptBuilder.fixedRules` and the adult-only checks always apply on top, and a
/// category can't switch them off: the brief is checked the same way as his request.
public struct StoryCategory: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// Who she is in this mode and how she talks.
    public var role: String
    /// Words and phrases that set the mood. One per line.
    public var seeds: [String]
    /// The arc, as ordered phases. One per line.
    public var arc: [String]
    /// Beats offered as chips, in their default order. One per line.
    public var beats: [String]
    /// Settings to pick from (one is drafted for him). One per line.
    public var settings: [String]
    /// Ends to pick from (one is drafted for him). One per line.
    public var ends: [String]
    /// `EroticLiterature.Voice` raw value used when this category starts a story.
    public var voice: String
    public var tone: String
    public var heat: String
    /// Default read length in minutes (`EroticLiterature.ReadLength`); 0 means the usual length.
    public var minutes: Int
    /// Stop at key moments and let him pick what happens next.
    public var choices: Bool

    public init(id: UUID = UUID(), name: String = "", role: String = "", seeds: [String] = [], arc: [String] = [],
                beats: [String] = [], settings: [String] = [], ends: [String] = [],
                voice: String = EroticLiterature.Voice.guided.rawValue,
                tone: String = EroticLiterature.Tone.any.rawValue,
                heat: String = EroticLiterature.Heat.any.rawValue, minutes: Int = 0, choices: Bool = false) {
        self.id = id
        self.name = name
        self.role = role
        self.seeds = seeds
        self.arc = arc
        self.beats = beats
        self.settings = settings
        self.ends = ends
        self.voice = voice
        self.tone = tone
        self.heat = heat
        self.minutes = minutes
        self.choices = choices
    }

    /// The length a story from this category starts at.
    public var length: EroticLiterature.ReadLength {
        minutes > 0 ? .nearest(minutes)
            : .standard(guided: voice == EroticLiterature.Voice.guided.rawValue)
    }

    public var displayName: String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? "Untitled" : n
    }

    /// Text typed one item per line, as a clean list.
    public static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

/// One story to write: a category plus what was picked for this run. His words (setting, end,
/// beats, must-have line, tweaks) share the 300-word counter.
public struct StoryRecipe: Codable, Equatable, Sendable {
    public var categoryID: UUID?
    public var setting: String
    public var end: String
    public var beats: [String]
    public var mustHave: String
    public var tweaks: [StoryTweak]
    /// Read length for this story in minutes; nil uses the category's.
    public var minutes: Int?
    /// Choice points for this story; nil uses the category's.
    public var choices: Bool?

    public init(categoryID: UUID? = nil, setting: String = "", end: String = "", beats: [String] = [],
                mustHave: String = "", tweaks: [StoryTweak] = [], minutes: Int? = nil,
                choices: Bool? = nil) {
        self.categoryID = categoryID
        self.setting = setting
        self.end = end
        self.beats = beats
        self.mustHave = mustHave
        self.tweaks = tweaks
        self.minutes = minutes
        self.choices = choices
    }

    /// The request in the shape the guide teaches: setting, the end, then beats in order.
    public var request: String {
        var lines: [String] = []
        let s = setting.trimmingCharacters(in: .whitespacesAndNewlines)
        let e = end.trimmingCharacters(in: .whitespacesAndNewlines)
        let picked = beats.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let must = mustHave.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.isEmpty { lines.append("Setting: \(s).") }
        if !e.isEmpty { lines.append("It builds to: \(e).") }
        if !picked.isEmpty { lines.append("Beats in order: " + picked.joined(separator: "; then ") + ".") }
        if !must.isEmpty { lines.append("Must include: \(must).") }
        for tweak in tweaks where !tweak.line.isEmpty { lines.append(tweak.line) }
        return lines.joined(separator: " ")
    }

    public var words: Int { EroticLiterature.promptWords(request) }
}

/// "Again, but…": one tap changes the last story and writes a new one.
public enum StoryTweak: String, Codable, CaseIterable, Sendable {
    case slower = "Slower"
    case longer = "Longer"
    case teasing = "More teasing"
    case differentSetting = "Different setting"

    /// The line added to the request. "Different setting" changes the setting and "Longer" moves
    /// to the next read length instead.
    public var line: String {
        switch self {
        case .slower: "Take it slower, and linger on each moment."
        case .longer: ""
        case .teasing: "More teasing and anticipation before each step."
        case .differentSetting: ""
        }
    }
}

/// A recipe he saved to run again with one tap.
public struct StoryFavorite: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var recipe: StoryRecipe

    public init(id: UUID = UUID(), name: String, recipe: StoryRecipe) {
        self.id = id
        self.name = name
        self.recipe = recipe
    }
}

/// Everything he keeps for categories, saved as one file on the phone.
public struct StoryCategoryLibrary: Codable, Equatable, Sendable {
    public var categories: [StoryCategory]
    public var favorites: [StoryFavorite]
    /// The last recipe written, for "Again, but…".
    public var last: StoryRecipe?

    public init(categories: [StoryCategory] = [], favorites: [StoryFavorite] = [], last: StoryRecipe? = nil) {
        self.categories = categories
        self.favorites = favorites
        self.last = last
    }

    public func category(_ id: UUID?) -> StoryCategory? {
        guard let id else { return nil }
        return categories.first { $0.id == id }
    }
}

extension StoryCategory {
    /// Words of the brief sent to the writer. Separate from his 300, capped so a part still fits
    /// the 4,096-token fallback window.
    public static let briefWordCap = 220

    /// The back-end brief for the writer: her role, mood words and the arc. Empty when nothing is set.
    public var brief: String {
        var lines: [String] = []
        let r = role.trimmingCharacters(in: .whitespacesAndNewlines)
        if !r.isEmpty { lines.append("Who she is in this story, and how she talks: \(r)") }
        if !seeds.isEmpty { lines.append("Words and phrases that set the mood: " + seeds.joined(separator: "; ") + ".") }
        if !arc.isEmpty {
            let steps = arc.enumerated().map { "\($0.offset + 1)) \($0.element)" }.joined(separator: " ")
            lines.append("The arc it follows, in order: \(steps)")
        }
        return EroticLiterature.clip(lines.joined(separator: "\n"), words: Self.briefWordCap)
    }

    /// A first draft for one tap: a setting and an end from his lists (not the ones used last time
    /// when there is a choice), and his beats in their default order. No model runs to make it.
    public func draft(avoiding last: StoryRecipe? = nil, pick: (Int) -> Int = { Int.random(in: 0..<max($0, 1)) }) -> StoryRecipe {
        StoryRecipe(categoryID: id,
                    setting: Self.choose(settings, avoiding: last?.setting, pick: pick),
                    end: Self.choose(ends, avoiding: last?.end, pick: pick),
                    beats: beats)
    }

    static func choose(_ options: [String], avoiding: String?, pick: (Int) -> Int) -> String {
        guard !options.isEmpty else { return "" }
        var pool = options
        if pool.count > 1, let avoiding { pool.removeAll { $0 == avoiding } }
        let i = min(max(pick(pool.count), 0), pool.count - 1)
        return pool[i]
    }

    /// The same recipe with a tweak applied. "Different setting" picks another of his settings.
    public func applying(_ tweak: StoryTweak, to recipe: StoryRecipe,
                         pick: (Int) -> Int = { Int.random(in: 0..<max($0, 1)) }) -> StoryRecipe {
        var next = recipe
        next.categoryID = id
        if tweak == .differentSetting {
            next.setting = Self.choose(settings, avoiding: recipe.setting, pick: pick)
        } else if tweak == .longer {
            let now = recipe.minutes.map(EroticLiterature.ReadLength.nearest) ?? length
            next.minutes = now.longer.rawValue
        } else if !next.tweaks.contains(tweak) {
            next.tweaks.append(tweak)
        }
        return next
    }
}

extension StoryCategory {
    private enum CodingKeys: String, CodingKey {
        case id, name, role, seeds, arc, beats, settings, ends, voice, tone, heat, minutes, choices
    }

    /// Fields added later decode with their defaults, so a category saved by an older build still opens.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id),
                  name: try c.decodeIfPresent(String.self, forKey: .name) ?? "",
                  role: try c.decodeIfPresent(String.self, forKey: .role) ?? "",
                  seeds: try c.decodeIfPresent([String].self, forKey: .seeds) ?? [],
                  arc: try c.decodeIfPresent([String].self, forKey: .arc) ?? [],
                  beats: try c.decodeIfPresent([String].self, forKey: .beats) ?? [],
                  settings: try c.decodeIfPresent([String].self, forKey: .settings) ?? [],
                  ends: try c.decodeIfPresent([String].self, forKey: .ends) ?? [],
                  voice: try c.decodeIfPresent(String.self, forKey: .voice) ?? EroticLiterature.Voice.guided.rawValue,
                  tone: try c.decodeIfPresent(String.self, forKey: .tone) ?? EroticLiterature.Tone.any.rawValue,
                  heat: try c.decodeIfPresent(String.self, forKey: .heat) ?? EroticLiterature.Heat.any.rawValue,
                  minutes: try c.decodeIfPresent(Int.self, forKey: .minutes) ?? 0,
                  choices: try c.decodeIfPresent(Bool.self, forKey: .choices) ?? false)
    }
}
