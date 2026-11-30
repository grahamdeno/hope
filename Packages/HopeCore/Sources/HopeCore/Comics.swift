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

    /// Pages are drawn at this aspect ratio (width / height), like a printed comic.
    public static let pageAspect = 2.0 / 3.0
    public static let maxPages = 12

    /// Someone in the comic besides her. Always an adult.
    public struct Character: Codable, Equatable, Sendable, Identifiable {
        public var id: UUID
        public var name: String
        public var look: String

        public init(id: UUID = UUID(), name: String, look: String) {
            self.id = id
            self.name = name
            self.look = look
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
        Everyone is an adult. Never include anyone under 18.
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
            scene = scene.replacingOccurrences(of: c.name, with: "an adult (\(c.look))", options: .caseInsensitive)
        }
        return "comic book panel, \(scene)"
    }

    /// A short line about a written page, for the next page's context.
    public static func storyLine(_ panels: [Panel]) -> String {
        panels.map(\.scene).filter { !$0.isEmpty }.joined(separator: "; ")
    }
}
