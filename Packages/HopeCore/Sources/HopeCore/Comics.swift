import Foundation

/// Adult comics, made in the Studio (never in the chat). Everyone in them is an adult.
public enum Comics {
    /// How the panels sit on a page.
    public enum Layout: String, Codable, Sendable, CaseIterable {
        case splash, two, three, four, five, six

        public var panelCount: Int {
            switch self {
            case .splash: 1
            case .two: 2
            case .three: 3
            case .four: 4
            case .five: 5
            case .six: 6
            }
        }

        public var label: String {
            switch self {
            case .splash: "Splash page"
            case .two: "2 panels"
            case .three: "3 panels"
            case .four: "4 panels"
            case .five: "5 panels"
            case .six: "6 panels"
            }
        }

        /// Rows of panels, top to bottom; each number is how many panels share that row.
        public var rows: [Int] {
            switch self {
            case .splash: [1]
            case .two: [1, 1]
            case .three: [1, 2]
            case .four: [2, 2]
            case .five: [2, 1, 2]
            case .six: [2, 2, 2]
            }
        }

        /// Panel frames in unit coordinates (0...1, origin top left), reading order, with gutters.
        public func frames(gutter: Double = 0.02) -> [Rect] {
            let rows = rows
            let rowHeight = (1 - gutter * Double(rows.count + 1)) / Double(rows.count)
            var result: [Rect] = []
            for (r, count) in rows.enumerated() {
                let y = gutter + Double(r) * (rowHeight + gutter)
                let width = (1 - gutter * Double(count + 1)) / Double(count)
                for c in 0..<count {
                    result.append(Rect(x: gutter + Double(c) * (width + gutter), y: y, width: width, height: rowHeight))
                }
            }
            return result
        }
    }

    public struct Rect: Equatable, Sendable {
        public var x, y, width, height: Double
    }

    /// Pages are drawn at this aspect ratio (width / height): 1414 x 2000, like a printed comic page.
    public static let pageAspect = 1414.0 / 2000.0
    public static let maxPages = 20
    public static let defaultPageCount = 8

    /// A rough drawing time shown before a comic starts now: about four panels a page plus the
    /// cover, at about 1.5 minutes a picture on the phone.
    public static func estimateMinutes(pages: Int) -> Int {
        let pictures = max(1, pages) * 4 + 1
        return Int((Double(pictures) * 1.5).rounded())
    }

    /// The locked comic look: one model, one sampler setup and fixed neutral style words, so every
    /// panel of every comic matches.
    public enum Look {
        public static let modelKind = ImageModelSpec.Kind.wai17
        public static let stepCount = 24
        public static let guidance: Float = 6.0
        public static let styleTags = "anime comic art, crisp clean lineart, soft cel shading, gentle painterly gradients, warm vibrant saturated palette, glossy detailed eyes, bright high-key lighting, clean simple background"
        public static let negative = "photo, photorealistic, 3d render, blurry, sketch, rough lines, monochrome, muddy colors, dark lighting, text, watermark, signature, speech bubble"
        /// `negative` as terms, for the last slot of `ImagePrompt.negative` (inside CLIP's budget, not after it).
        public static var negativeTerms: [String] {
            negative.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        public static func spec(from base: ImageModelSpec) -> ImageModelSpec {
            var spec = base
            spec.stepCount = stepCount
            spec.guidanceScale = guidance
            spec.karras = true
            return spec
        }
    }

    /// Someone in the comic besides her. Always an adult, an original fictional character described
    /// only in words.
    public struct Character: Codable, Equatable, Sendable, Identifiable {
        public var id: UUID
        public var name: String
        public var look: String
        /// Fixed per character, so they look the same in every panel.
        public var seed: Int?
        /// Stated in the outline (nil in comics made before the director sheet: read from the look).
        public var gender: DirectorRow.Gender?

        public init(id: UUID = UUID(), name: String, look: String, seed: Int? = nil, gender: DirectorRow.Gender? = nil) {
            self.id = id
            self.name = name
            self.look = look
            self.seed = seed
            self.gender = gender
        }
    }

    /// A cast member's gender from their look words when the outline didn't state it. Defaults to a
    /// man (the other lead is usually him, and a man drawn as a woman was the common failure).
    public static func inferGender(_ look: String) -> DirectorRow.Gender {
        let lower = " " + look.lowercased() + " "
        let woman = lower.range(of: "\\b(woman|women|female|lady|she|her|girlfriend|wife)\\b", options: .regularExpression)
        let man = lower.range(of: "\\b(man|men|male|gentleman|guy|he|his|him|beard|bearded|stubble|boyfriend|husband)\\b", options: .regularExpression)
        switch (woman, man) {
        case (let w?, let m?): return w.lowerBound < m.lowerBound ? .woman : .man
        case (.some, nil): return .woman
        default: return .man
        }
    }

    /// Reads "woman", "man", "female", "male" (nil for anything else).
    public static func gender(_ text: String) -> DirectorRow.Gender? {
        let lower = text.lowercased().trimmingCharacters(in: .whitespaces)
        if ["woman", "female", "f", "adult woman"].contains(lower) { return .woman }
        if ["man", "male", "m", "adult man"].contains(lower) { return .man }
        return nil
    }

    /// The director fields the script writes for a panel (raw text; `DirectorSheet.panelRow` reads them).
    public struct PanelDirection: Codable, Equatable, Sendable {
        public var people = ""
        public var placement = ""
        public var camera = ""
        public var setting = ""
        public var action = ""
        public var change = ""
        public var tone = ""
        public var not = ""
        /// The scene these fields were written for: when he rewrites the scene by hand, the old
        /// direction no longer applies and the row is worked out from the new scene instead.
        public var writtenFor = ""
        public init() {}
        public var texts: [String] { [people, placement, camera, setting, action, change, tone, not] }
        /// The direction for this panel's current scene, or nil when the scene was changed since.
        public func current(for scene: String) -> PanelDirection? { writtenFor == scene ? self : nil }
        public var isEmpty: Bool { texts.allSatisfy(\.isEmpty) }
    }

    /// One panel of the script, editable by hand.
    public struct Panel: Codable, Equatable, Sendable, Identifiable {
        public var id: UUID
        public var scene: String
        public var framing: ImagePrompt.Framing
        public var speaker: String
        public var dialogue: String
        public var caption: String
        /// The rendered picture inside Application Support/Hope/Images, if made.
        public var fileName: String?
        public var seed: Int?
        /// Set when the panel can't be drawn.
        public var note: String?
        /// He hearted this panel's picture (nil in comics saved before build 18).
        public var hearted: Bool?
        /// Its director fields from the script (nil in comics written before the director sheet).
        public var direction: PanelDirection?
        public var isHearted: Bool { hearted == true }

        public init(id: UUID = UUID(), scene: String = "", framing: ImagePrompt.Framing = .waistUp,
                    speaker: String = "", dialogue: String = "", caption: String = "") {
            self.id = id
            self.scene = scene
            self.framing = framing
            self.speaker = speaker
            self.dialogue = dialogue
            self.caption = caption
        }
    }

    public struct Page: Codable, Equatable, Sendable, Identifiable {
        public var id: UUID
        public var layout: Layout
        public var panels: [Panel]

        public init(id: UUID = UUID(), layout: Layout, panels: [Panel] = []) {
            self.id = id
            self.layout = layout
            self.panels = panels
            fitPanels()
        }

        /// Adds empty panels or drops extra ones so the page has exactly as many as its layout.
        public mutating func fitPanels() {
            if panels.count > layout.panelCount { panels = Array(panels.prefix(layout.panelCount)) }
            while panels.count < layout.panelCount { panels.append(Panel()) }
        }
    }

    // MARK: Script

    /// Asks the chat model for one page of the script.
    /// `lastShot` is the camera of the panel just before this page (so the first panel doesn't repeat it).
    public static func scriptInstruction(premise: String, herName: String, others: [Character], page: Int,
                                         pageCount: Int, panelCount: Int, story: String, lastShot: String = "",
                                         storyline: Storyline? = nil) -> String {
        let cast = ([herName.isEmpty ? "you (a woman)" : "you (\(herName), a woman)"]
                    + others.map { "\($0.name) (\(($0.gender ?? inferGender($0.look)).rawValue), \($0.look))" })
            .joined(separator: "; ")
        let soFar = story.isEmpty ? "" : " What happened on earlier pages: \(story)."
        let before = lastShot.isEmpty ? "" : " The panel before this page was \(lastShot)."
        let plan = storyline.flatMap { $0.pageGuidance(page: page) }.map { " " + $0 } ?? ""
        return """
        You're writing an adult comic with him. Premise: \(premise). Cast, all adults over 18: \(cast).\(plan)\(soFar)\(before) \
        You are the lead: you are in every panel, and every panel's PEOPLE starts with you. \
        Write page \(page) of \(pageCount): exactly \(panelCount) panel\(panelCount == 1 ? "" : "s"). One line per \
        panel and nothing else, in this exact form:
        PANEL n | FRAMING: close-up or waist-up or full-body or wide | SCENE: what the camera sees, under 25 words, no \
        text or signs | PEOPLE: who is in the frame (you and/or cast names) | PLACEMENT: who is on the left and right, \
        or in the foreground or background; same scale unless one is farther away | CAMERA: eye level, low or high \
        angle | SETTING: place, time of day, lighting | ACTION: what each person does and their expression | CHANGE: \
        how this shot differs from the panel before | TONE: ordinary, romantic, sensual or erotic, then the visible \
        cues that carry it (how close they are, gaze, touch, lighting, clothing) | NOT: what must not be in the \
        picture, or none | SPEAKER: a name from the cast, or none | DIALOGUE: what they say, under 15 words, or none \
        | CAPTION: narration, under 12 words, or none
        Never use the same framing and angle in two panels in a row.\(storyline == nil ? "" : "\nEach panel's TONE is sensual or erotic, unless his idea plainly asks for something gentler.")
        Everyone is an adult. Never include anyone under 18, and never mention or show his children or anyone's children.
        """
    }

    /// Reads the chat model's script lines. Lines that aren't panels are ignored; missing fields are empty.
    /// Accepts one line per panel ("PANEL 1 | SCENE: …") and panels written over several lines
    /// ("PANEL 1" then "SCENE: …" on the next lines).
    public static func parseScript(_ text: String) -> [Panel] {
        parseNumberedScript(text).map(\.panel)
    }

    /// The panels in the order written, with the number each was given (nil when unnumbered).
    static func with(_ direction: PanelDirection?, _ change: (inout PanelDirection) -> Void) -> PanelDirection {
        var d = direction ?? PanelDirection()
        change(&d)
        return d
    }

    public static func parseNumberedScript(_ text: String) -> [(number: Int?, panel: Panel)] {
        var result: [(number: Int?, panel: Panel)] = []
        let keys: Set<String> = ["FRAMING", "SCENE", "SPEAKER", "DIALOGUE", "CAPTION",
                                 "PEOPLE", "PLACEMENT", "CAMERA", "SETTING", "ACTION", "CHANGE", "TONE", "NOT"]
        func apply(_ field: Substring, to panel: inout Panel) {
            let parts = field.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { return }
            let key = parts[0].trimmingCharacters(in: CharacterSet(charactersIn: " *-#")).uppercased()
            guard keys.contains(key) else { return }
            var value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " *\"“”"))
            if value.lowercased() == "none" || value.lowercased() == "n/a" { value = "" }
            switch key {
            case "FRAMING":
                panel.framing = ImagePrompt.explicitFraming(value.replacingOccurrences(of: "-", with: " "))
                    ?? (value.lowercased().contains("wide") ? .fullBody : .waistUp)
                if value.lowercased().contains("wide") { panel.direction = with(panel.direction) { $0.camera = ($0.camera + " wide").trimmingCharacters(in: .whitespaces) } }
            case "SCENE": panel.scene = value
            case "SPEAKER": panel.speaker = value
            case "DIALOGUE": panel.dialogue = value
            case "CAPTION": panel.caption = value
            case "PEOPLE": panel.direction = with(panel.direction) { $0.people = value }
            case "PLACEMENT": panel.direction = with(panel.direction) { $0.placement = value }
            case "CAMERA": panel.direction = with(panel.direction) { $0.camera = ($0.camera + " " + value).trimmingCharacters(in: .whitespaces) }
            case "SETTING": panel.direction = with(panel.direction) { $0.setting = value }
            case "ACTION": panel.direction = with(panel.direction) { $0.action = value }
            case "CHANGE": panel.direction = with(panel.direction) { $0.change = value }
            case "TONE": panel.direction = with(panel.direction) { $0.tone = value }
            case "NOT": panel.direction = with(panel.direction) { $0.not = value }
            default: break
            }
        }
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: " *-#"))
            if line.uppercased().hasPrefix("PANEL") {
                var panel = Panel()
                let segments = line.split(separator: "|")
                // "PANEL 2", "PANEL 2:", "PANEL 2: SCENE: …" — the number, then maybe a field.
                let head: Substring = segments.first.map { $0.dropFirst(5) } ?? ""
                let fromNumber: Substring = head.drop(while: { (c: Swift.Character) in !c.isNumber })
                let digits: Substring = fromNumber.prefix(while: { (c: Swift.Character) in c.isNumber })
                let afterNumber: Substring = fromNumber.dropFirst(digits.count)
                    .drop(while: { (c: Swift.Character) in c == ":" || c == "." || c == ")" || c == "*" || c == " " })
                apply(afterNumber, to: &panel)
                for field in segments.dropFirst() { apply(field, to: &panel) }
                result.append((Int(digits), panel))
            } else if !result.isEmpty {
                // A field on its own line belongs to the panel above it.
                var panel = result[result.count - 1].panel
                for field in line.split(separator: "|") { apply(field, to: &panel) }
                result[result.count - 1].panel = panel
            }
        }
        for i in result.indices where result[i].panel.direction != nil {
            let scene = result[i].panel.scene
            result[i].panel.direction?.writtenFor = scene
        }
        return result
    }

    // MARK: Every page gets its text

    /// Enough room for every panel line (about 170 tokens each with the director fields) so a long
    /// page isn't cut off.
    public static func scriptTokens(panelCount: Int) -> Int { 80 + 200 * min(max(panelCount, 1), 6) }

    /// A panel counts as written when it has a scene (a refused panel carries a note instead).
    public static func isWritten(_ panel: Panel) -> Bool {
        !panel.scene.isEmpty || (panel.note.map { !$0.hasPrefix(unwrittenPrefix) } ?? false)
    }
    static let unwrittenPrefix = "She couldn't write this panel"

    /// Pages (0-based) with a panel that hasn't been written.
    public static func unwrittenPages(_ pages: [Page]) -> [Int] {
        pages.indices.filter { pages[$0].panels.contains { !isWritten($0) } }
    }

    /// Asks again for only the panels that were left out.
    public static func missingPanelsInstruction(_ base: String, missing: [Int]) -> String {
        let list = missing.map { String($0 + 1) }.joined(separator: ", ")
        return base + "\nWrite only panel\(missing.count == 1 ? "" : "s") \(list) of this page now, one line each, numbered PANEL \(list)."
    }

    public struct PageResult: Sendable {
        public var panels: [Panel]
        /// Panels (0-based) still not written after every attempt.
        public var missing: [Int]
        public var error: String?
    }

    /// Writes one page so every panel gets its text: asks, places each panel by its number, and asks
    /// again (up to `attempts` times in all) for only the ones left out. Never returns a silent blank:
    /// anything still missing is listed, with the error if there was one.
    public static func writePage(panelCount: Int, attempts: Int = 3, isCancelled: @Sendable () -> Bool = { false },
                                 ask: (_ missing: [Int]?) async throws -> String) async -> PageResult {
        let count = min(max(panelCount, 1), 6)
        var panels = Array(repeating: Panel(), count: count)
        var missing = Array(0..<count)
        var lastError: String?
        for attempt in 0..<max(attempts, 1) where !missing.isEmpty && !isCancelled() {
            do {
                let text = try await ask(attempt == 0 ? nil : missing)
                lastError = nil
                let written = parseNumberedScript(text)
                var unplaced: [Panel] = []
                for item in written {
                    if let n = item.number, (1...count).contains(n), missing.contains(n - 1), isWritten(item.panel) {
                        panels[n - 1] = item.panel
                        missing.removeAll { $0 == n - 1 }
                    } else if isWritten(item.panel) {
                        unplaced.append(item.panel)
                    }
                }
                // Unnumbered (or misnumbered) panels fill the gaps in order.
                for panel in unplaced {
                    guard let slot = missing.first else { break }
                    panels[slot] = panel
                    missing.removeFirst()
                }
            } catch {
                lastError = error.localizedDescription
            }
        }
        return PageResult(panels: panels, missing: missing, error: lastError)
    }

    /// The note on a panel she couldn't write.
    public static func unwrittenNote(_ error: String?) -> String {
        unwrittenPrefix + (error.map { " (\($0))" } ?? "") + ". Tap “Write the missing pages” to try again."
    }

    /// Hard rule: any text in the comic that mentions a minor is refused.
    public static func mentionsMinor(_ texts: [String]) -> Bool {
        texts.contains { ImagePrompt.mentionsMinor(ImagePrompt.withoutPetNames($0)) }
    }

    public static func mentionsMinor(_ panel: Panel) -> Bool {
        mentionsMinor([panel.scene, panel.speaker, panel.dialogue, panel.caption] + (panel.direction?.texts ?? []))
    }

    /// What the image model is asked to draw for a panel: the scene, the framing and the other cast
    /// members who appear in it (her look is added by the image prompt). Speech never goes to it.
    public static func panelScene(_ panel: Panel, others: [Character]) -> String {
        let present = others.filter { c in
            !c.name.isEmpty && (panel.scene.localizedCaseInsensitiveContains(c.name) || panel.speaker.localizedCaseInsensitiveContains(c.name))
        }
        var scene = panel.scene
        for c in present {
            // A short version of their fixed look, so the panel's action still fits in the prompt.
            let look = ImagePrompt.clipWords(c.look, budget: 8)
            // Their gender stays with them ("an adult man"), so a man is never drawn as a woman.
            let who = "an adult \((c.gender ?? inferGender(c.look)).rawValue)"
            if scene.localizedCaseInsensitiveContains(c.name) {
                scene = scene.replacingOccurrences(of: c.name, with: "\(who) (\(look))", options: .caseInsensitive)
            } else {
                // Only named as the speaker: they're in the panel too, with their fixed look.
                scene += ", with \(who) (\(look))"
            }
        }
        return scene
    }

    /// His change for one panel ("make it night") leads its scene, so it wins CLIP's room.
    public static func editedScene(_ scene: String, edit: String) -> String {
        let edit = edit.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !edit.isEmpty else { return scene }
        let base = scene.trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty ? edit : edit + ", " + base
    }

    /// A hearted panel as a recipe for the favored words (photos, comics, the nightly premise). The
    /// other characters' names never leave the comic; they become "another adult". Seed 0: a comic
    /// panel's seed is never reused for a chat photo.
    public static func heartRecipe(_ panel: Panel, others: [Character]) -> PhotoRecipe? {
        guard panel.isHearted, !panel.scene.isEmpty, !mentionsMinor(panel) else { return nil }
        var scene = panel.scene
        for c in others where !c.name.isEmpty { scene = scene.replacingOccurrences(of: c.name, with: "another adult", options: .caseInsensitive) }
        return PhotoRecipe(prompt: scene, negative: "", scene: scene, request: panel.framing.keywords, framing: panel.framing.label,
                           seed: 0, model: "comic panel", steps: Look.stepCount, guidance: Look.guidance, size: 0)
    }

    /// A short line about a written page, for the next page's context.
    public static func storyLine(_ panels: [Panel]) -> String {
        panels.map(\.scene).filter { !$0.isEmpty }.joined(separator: "; ")
    }

    // MARK: One-prompt comics

    /// The plan for a whole comic from one story prompt: title, cast with fixed look tags, and one
    /// line per page.
    public struct Outline: Equatable, Sendable {
        public var title: String
        public var cast: [Character]
        public var pages: [(panels: Int, summary: String)]
        public static func == (a: Outline, b: Outline) -> Bool {
            a.title == b.title && a.cast == b.cast && a.pages.map(\.panels) == b.pages.map(\.panels) && a.pages.map(\.summary) == b.pages.map(\.summary)
        }
    }

    /// Room for the outline reply: title, cast, and a panel line per page (about 20 tokens each).
    /// With a storyline the page lines carry no summary (the beat is the summary).
    public static func outlineTokens(pageCount: Int, withStoryline: Bool) -> Int {
        let pages = min(max(pageCount, 1), maxPages)
        return withStoryline ? 300 + 30 * pages : 700
    }

    public static func outlineInstruction(prompt: String, pageCount: Int, herName: String, storyline: Storyline? = nil) -> String {
        let her = herName.isEmpty ? "you" : "you (\(herName))"
        if let storyline, !storyline.beats.isEmpty {
            return """
            You're planning an adult comic with him from this story idea: \(prompt). The story is already planned, one beat \
            per page. \(storyline.digest(around: nil)) The cast is \(her) plus the other adult(s) the story names \
            (use the names the story uses); everyone is an adult over 18. You are the lead and in every panel of every page. Reply in exactly this form and nothing else:
            TITLE: a short title
            CHARACTER: name | woman or man | fixed look tags (adult, hair, eyes, build, outfit), under 20 words
            (one CHARACTER line per other cast member; don't list yourself)
            PAGE n | PANELS: 1 to 6
            Pick the panel count that suits each page's beat (more panels for a beat with several movements, fewer for \
            one strong image). Write exactly \(pageCount) PAGE lines. Never include anyone under 18, and never mention or show \
            his children or anyone's children.
            """
        }
        return """
        You're planning an adult comic with him from this story idea: \(prompt). The cast is \(her) plus anyone \
        else the story needs; everyone is an adult over 18. You are the lead and in every panel of every page. Reply in exactly this form and nothing else:
        TITLE: a short title
        CHARACTER: name | woman or man | fixed look tags (adult, hair, eyes, build, outfit), under 20 words
        (one CHARACTER line per other cast member; don't list yourself)
        PAGE n | PANELS: 1 to 6 | SUMMARY: what happens on the page, under 25 words
        Write exactly \(pageCount) PAGE lines. Never include anyone under 18, and never mention or show his children or anyone's children.
        """
    }

    // MARK: Storyline

    /// The story developed from his short idea, before the outline and the director rows: a short
    /// through-line (who they are to each other, where) and one beat per page.
    public struct Storyline: Equatable, Sendable {
        public var line: String
        public var beats: [String]
        public init(line: String = "", beats: [String] = []) {
            self.line = line
            self.beats = beats
        }

        public var isEmpty: Bool { beats.allSatisfy(\.isEmpty) }

        /// The beat for a page (0-based), or "" when there isn't one.
        public func beat(at index: Int) -> String { beats.indices.contains(index) ? beats[index] : "" }

        /// Saved with the comic so a resumed or rewritten page stays on its beat.
        public var text: String {
            var rows: [String] = line.isEmpty ? [] : ["LINE: \(line)"]
            rows += beats.enumerated().map { "BEAT \($0.offset + 1): \($0.element)" }
            return rows.joined(separator: "\n")
        }

        func clipped(_ beat: String, words: Int) -> String {
            let parts = beat.split(separator: " ")
            return parts.count <= words ? beat : parts.prefix(words).joined(separator: " ") + "…"
        }

        /// The whole plan in a few lines. With a page (1-based) its neighbours are in full and the rest
        /// are clipped to a few words, so a 20-page plan stays small in the prompt.
        func digest(around page: Int?) -> String {
            var items: [String] = []
            for (i, beat) in beats.enumerated() where !beat.isEmpty {
                let near = page.map { abs($0 - 1 - i) <= 1 } ?? true
                items.append("\(i + 1): " + (near ? beat : clipped(beat, words: 9)))
            }
            let head = line.isEmpty ? "" : "Through-line: \(line) "
            return head + "Beats by page: " + items.joined(separator: " | ") + "."
        }

        /// What a page's script is told about the plan (nil when there is no beat for it).
        func pageGuidance(page: Int) -> String? {
            let mine = beat(at: page - 1)
            guard !mine.isEmpty else { return nil }
            return """
            STORYLINE. \(digest(around: page)) This page's beat: \(mine). Show this beat and only this beat. Every \
            panel is charged from the first one (no scene-setting, talking-only, walking or waiting panels); each panel \
            changes at least one thing from the one before (action, pose, who leads, camera or setting); this page goes \
            further than the page before it and holds back nothing for later pages' beats.
            """
        }
    }

    /// Beats asked for per reply. A 20-page plan is asked for in two replies so each fits.
    public static let storylineChunk = 10

    /// The 0-based page ranges asked for, in order.
    public static func storylineRanges(pageCount: Int) -> [Range<Int>] {
        let count = min(max(pageCount, 1), maxPages)
        return stride(from: 0, to: count, by: storylineChunk).map { $0..<min($0 + storylineChunk, count) }
    }

    /// Room for one storyline reply of `beats` beats (about 45 tokens each, plus the through-line).
    public static func storylineTokens(beats: Int) -> Int { 120 + 60 * min(max(beats, 1), storylineChunk) }

    /// Asks the chat model for the beats of `range` (0-based pages). The first reply also gives the
    /// through-line; later replies get it and the beats so far, so the story keeps rising.
    public static func storylineInstruction(prompt: String, pageCount: Int, herName: String,
                                            range: Range<Int>, soFar: Storyline = Storyline()) -> String {
        let her = herName.isEmpty ? "you" : "you (\(herName))"
        let first = range.lowerBound + 1, last = range.upperBound
        let form = soFar.line.isEmpty ? """
        LINE: one sentence: who the adults are to each other and where it happens (name each other adult; give a woman or \
        man for each)
        BEAT n: ...
        """ : "BEAT n: ..."
        let earlier = soFar.isEmpty ? "" : " Already planned: \(soFar.digest(around: nil))"
        let ending = last == min(max(pageCount, 1), maxPages)
            ? " The last page is the most intense beat of all: no wind-down, no aftermath, no epilogue."
            : " Keep rising: the next pages must go further than these."
        return """
        You're developing the storyline of an adult comic with him from this short idea: \(prompt). The cast is \(her) plus \
        any other adult the story needs; everyone is an adult over 18. You are the lead: every beat has you in it. Write one beat for each of pages \(first) to \(last) of \
        \(pageCount), one page per beat.\(earlier)
        Pacing rules:
        - Page 1 starts in the middle of it, already charged. No meeting, arrival, small talk or scene-setting page.
        - Every beat is a charged beat for its page's picture, never a plot-only beat (talking, walking, waiting).
        - Progress by escalation, not delay: each beat goes further than the one before (closer bodies, more touch, less \
        clothing, a bolder pose, a new position or setting).
        - Each beat changes at least one thing from the previous beat (the action, the pose, who leads, the camera, the setting).
        - The through-line stays in the background, never on a page of its own.
        - Tone is sensual or erotic from page 1 and stays there, unless the idea plainly asks for something gentler; then \
        follow the idea with the same pacing, one strong image-worthy beat per page.
        - Describe each beat structurally in under 22 words: what happens, who leads, how the charge rises. Name the \
        people and the setting, and keep each beat charged.\(ending)
        Reply in exactly this form and nothing else:
        \(form)
        Write exactly \(range.count) BEAT lines, numbered \(first) to \(last). Never include anyone under 18, and never \
        mention or show his children or anyone's children.
        """
    }

    /// Reads "LINE:" and "BEAT n:" lines. Beats land at their number (1-based) within `range`; ones left out stay empty.
    public static func parseStoryline(_ text: String, range: Range<Int>) -> Storyline {
        var line = ""
        var beats = Array(repeating: "", count: range.count)
        var next = 0
        for raw in text.split(whereSeparator: \.isNewline) {
            let item = raw.trimmingCharacters(in: CharacterSet(charactersIn: " *-#"))
            let upper = item.uppercased()
            if upper.hasPrefix("LINE:") {
                line = item.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: " *\"“”"))
            } else if upper.hasPrefix("BEAT") {
                let parts = item.split(separator: ":", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " *\"“”"))
                let digits = parts[0].filter(\.isNumber)
                var slot = next
                if let n = Int(digits), range.contains(n - 1) { slot = n - 1 - range.lowerBound }
                guard beats.indices.contains(slot), !value.isEmpty else { continue }
                beats[slot] = value
                next = slot + 1
            }
        }
        return Storyline(line: line, beats: beats)
    }

    /// The chunks put together: the first chunk's through-line and every chunk's beats in page order.
    public static func joinStoryline(_ parts: [Storyline]) -> Storyline {
        Storyline(line: parts.first { !$0.line.isEmpty }?.line ?? "", beats: parts.flatMap(\.beats))
    }

    /// Reads a saved storyline (see `Storyline.text`) for every page.
    public static func parseSavedStoryline(_ text: String, pageCount: Int) -> Storyline {
        let count = min(max(pageCount, 1), maxPages)
        return parseStoryline(text, range: 0..<count)
    }

    public static func parseOutline(_ text: String, pageCount: Int, maxPanelsPerPage: Int = 6) -> Outline {
        let panelCap = min(max(maxPanelsPerPage, 1), 6)

        var title = ""
        var cast: [Character] = []
        var pages: [(panels: Int, summary: String)] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: " *-#"))
            let upper = line.uppercased()
            if upper.hasPrefix("TITLE:") {
                title = line.dropFirst(6).trimmingCharacters(in: CharacterSet(charactersIn: " *\"“”"))
            } else if upper.hasPrefix("CHARACTER:") {
                let parts = line.dropFirst(10).split(separator: "|", maxSplits: 2).map { $0.trimmingCharacters(in: .whitespaces) }
                guard let name = parts.first, !name.isEmpty, cast.count < 6 else { continue }
                // "name | man | look" (the director sheet's form) or the older "name | look".
                if parts.count > 2, let stated = gender(parts[1]) {
                    cast.append(Character(name: name, look: parts[2], gender: stated))
                } else {
                    let look = parts.dropFirst().joined(separator: ", ")
                    cast.append(Character(name: name, look: look, gender: inferGender(look)))
                }
            } else if upper.hasPrefix("PAGE") {
                var panels = 4
                var summary = ""
                for field in line.split(separator: "|").dropFirst() {
                    let kv = field.split(separator: ":", maxSplits: 1)
                    guard kv.count == 2 else { continue }
                    let key = kv[0].trimmingCharacters(in: .whitespaces).uppercased()
                    let value = kv[1].trimmingCharacters(in: .whitespaces)
                    if key == "PANELS", let n = Int(value.filter(\.isNumber).prefix(1)) { panels = min(max(n, 1), panelCap) }
                    if key == "SUMMARY" { summary = value }
                }
                pages.append((panels, summary))
            }
        }
        // Exactly the asked number of pages; missing ones get four panels and no summary.
        let count = min(max(pageCount, 1), maxPages)
        if pages.count > count { pages = Array(pages.prefix(count)) }
        while pages.count < count { pages.append((4, "")) }
        return Outline(title: title, cast: cast, pages: pages)
    }

    /// Layout for a page with `panels` panels.
    public static func layout(panels: Int) -> Layout {
        Layout.allCases.first { $0.panelCount == min(max(panels, 1), 6) } ?? .four
    }

    /// The cast members who appear in a panel (by name in its scene or as its speaker).
    public static func present(in panel: Panel, others: [Character]) -> [Character] {
        others.filter { c in
            !c.name.isEmpty && (panel.scene.localizedCaseInsensitiveContains(c.name) || panel.speaker.localizedCaseInsensitiveContains(c.name))
        }
    }

    /// Which seed a panel uses: hers when she's in it (nil = her saved look seed), otherwise the
    /// fixed seed of the first other character in it.
    public static func panelSeed(_ panel: Panel, others: [Character], herName: String) -> UInt32? {
        guard let first = present(in: panel, others: others).first else { return nil }
        if !herName.isEmpty, panel.scene.localizedCaseInsensitiveContains(herName) || panel.speaker.localizedCaseInsensitiveContains(herName) {
            return nil
        }
        return first.seed.map { UInt32(truncatingIfNeeded: $0) }
    }

    /// The cover: her and the cast in one striking scene from the story, framed for a title.
    public static func coverScene(title: String, summary: String) -> String {
        "comic book cover, dynamic composition, characters in the foreground, \(summary.isEmpty ? title : summary), space at the top for the title"
    }
}
