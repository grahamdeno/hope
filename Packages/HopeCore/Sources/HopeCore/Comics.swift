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
    public static let maxPages = 12
    public static let defaultPageCount = 8

    /// The locked comic look: one model, one sampler setup and fixed neutral style words, so every
    /// panel of every comic matches.
    public enum Look {
        public static let modelKind = ImageModelSpec.Kind.wai17
        public static let stepCount = 24
        public static let guidance: Float = 6.0
        public static let styleTags = "anime comic art, crisp clean lineart, soft cel shading, gentle painterly gradients, warm vibrant saturated palette, glossy detailed eyes, bright high-key lighting, clean simple background"
        public static let negative = "photo, photorealistic, 3d render, blurry, sketch, rough lines, monochrome, muddy colors, dark lighting, text, watermark, signature, speech bubble"
        public static func spec(from base: ImageModelSpec) -> ImageModelSpec {
            var spec = base
            spec.stepCount = stepCount
            spec.guidanceScale = guidance
            spec.karras = true
            return spec
        }
    }

    /// Someone in the comic besides her. Always an adult.
    public struct Character: Codable, Equatable, Sendable, Identifiable {
        public var id: UUID
        public var name: String
        public var look: String
        /// Fixed per character, so they look the same in every panel.
        public var seed: Int?

        public init(id: UUID = UUID(), name: String, look: String, seed: Int? = nil) {
            self.id = id
            self.name = name
            self.look = look
            self.seed = seed
        }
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
    public static func scriptInstruction(premise: String, herName: String, others: [Character], page: Int,
                                         pageCount: Int, panelCount: Int, story: String) -> String {
        let cast = ([herName.isEmpty ? "you" : "you (\(herName))"] + others.map { "\($0.name) (\($0.look))" })
            .joined(separator: "; ")
        let soFar = story.isEmpty ? "" : " What happened on earlier pages: \(story)."
        return """
        You're writing an adult comic with him. Premise: \(premise). Cast, all adults over 18: \(cast).\(soFar) \
        Write page \(page) of \(pageCount): exactly \(panelCount) panel\(panelCount == 1 ? "" : "s"). One line per \
        panel and nothing else, in this exact form:
        PANEL n | FRAMING: close-up or waist-up or full-body | SCENE: what the camera sees, under 25 words, no \
        text or signs | SPEAKER: a name from the cast, or none | DIALOGUE: what they say, under 15 words, or none \
        | CAPTION: narration, under 12 words, or none
        Everyone is an adult. Never include anyone under 18, and never mention or show his children or anyone's children.
        """
    }

    /// Reads the chat model's script lines. Lines that aren't panels are ignored; missing fields are empty.
    public static func parseScript(_ text: String) -> [Panel] {
        var panels: [Panel] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: " *-#"))
            guard line.uppercased().hasPrefix("PANEL") else { continue }
            var panel = Panel()
            for field in line.split(separator: "|").dropFirst() {
                let parts = field.split(separator: ":", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let key = parts[0].trimmingCharacters(in: CharacterSet(charactersIn: " *")).uppercased()
                var value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " *\"“”"))
                if value.lowercased() == "none" || value.lowercased() == "n/a" { value = "" }
                switch key {
                case "FRAMING": panel.framing = ImagePrompt.explicitFraming(value.replacingOccurrences(of: "-", with: " ")) ?? .waistUp
                case "SCENE": panel.scene = value
                case "SPEAKER": panel.speaker = value
                case "DIALOGUE": panel.dialogue = value
                case "CAPTION": panel.caption = value
                default: break
                }
            }
            panels.append(panel)
        }
        return panels
    }

    /// Hard rule: any text in the comic that mentions a minor is refused.
    public static func mentionsMinor(_ texts: [String]) -> Bool {
        texts.contains { ImagePrompt.mentionsMinor(ImagePrompt.withoutPetNames($0)) }
    }

    public static func mentionsMinor(_ panel: Panel) -> Bool {
        mentionsMinor([panel.scene, panel.speaker, panel.dialogue, panel.caption])
    }

    /// What the image model is asked to draw for a panel: the scene, the framing and the other cast
    /// members who appear in it (her look is added by the image prompt). Speech never goes to it.
    public static func panelScene(_ panel: Panel, others: [Character]) -> String {
        let present = others.filter { c in
            !c.name.isEmpty && (panel.scene.localizedCaseInsensitiveContains(c.name) || panel.speaker.localizedCaseInsensitiveContains(c.name))
        }
        var scene = panel.scene
        for c in present {
            if scene.localizedCaseInsensitiveContains(c.name) {
                scene = scene.replacingOccurrences(of: c.name, with: "an adult (\(c.look))", options: .caseInsensitive)
            } else {
                // Only named as the speaker: they're in the panel too, with their fixed look.
                scene += ", with an adult (\(c.look))"
            }
        }
        return "comic book panel, \(scene)"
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

    public static func outlineInstruction(prompt: String, pageCount: Int, herName: String) -> String {
        let her = herName.isEmpty ? "you" : "you (\(herName))"
        return """
        You're planning an adult comic with him from this story idea: \(prompt). The cast is \(her) plus anyone \
        else the story needs; everyone is an adult over 18. Reply in exactly this form and nothing else:
        TITLE: a short title
        CHARACTER: name | fixed look tags (adult, hair, eyes, build, outfit), under 20 words
        (one CHARACTER line per other cast member; don't list yourself)
        PAGE n | PANELS: 1 to 6 | SUMMARY: what happens on the page, under 25 words
        Write exactly \(pageCount) PAGE lines. Never include anyone under 18, and never mention or show his children or anyone's children.
        """
    }

    public static func parseOutline(_ text: String, pageCount: Int) -> Outline {
        var title = ""
        var cast: [Character] = []
        var pages: [(panels: Int, summary: String)] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: " *-#"))
            let upper = line.uppercased()
            if upper.hasPrefix("TITLE:") {
                title = line.dropFirst(6).trimmingCharacters(in: CharacterSet(charactersIn: " *\"“”"))
            } else if upper.hasPrefix("CHARACTER:") {
                let parts = line.dropFirst(10).split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard let name = parts.first, !name.isEmpty, cast.count < 6 else { continue }
                cast.append(Character(name: name, look: parts.count > 1 ? parts[1] : ""))
            } else if upper.hasPrefix("PAGE") {
                var panels = 4
                var summary = ""
                for field in line.split(separator: "|").dropFirst() {
                    let kv = field.split(separator: ":", maxSplits: 1)
                    guard kv.count == 2 else { continue }
                    let key = kv[0].trimmingCharacters(in: .whitespaces).uppercased()
                    let value = kv[1].trimmingCharacters(in: .whitespaces)
                    if key == "PANELS", let n = Int(value.filter(\.isNumber).prefix(1)) { panels = min(max(n, 1), 6) }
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
