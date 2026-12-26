import Foundation

/// The director sheet: one row for every picture (comic panels and the cover, caption pictures,
/// chat photos), set before it is drawn and never shown. The row is turned into short image-model
/// tags in priority order, so what matters most survives CLIP's 77-token cut, and the comic judge
/// (`ComicJudge`) checks the finished picture against it.
///
/// Hard rules: everyone in a row is an adult. The opening of every prompt names who is in the frame
/// and carries an adult marker; every row's text goes through `ImagePrompt.mentionsMinor` like any
/// prompt, and the negative prompt keeps the minor terms first.
public struct DirectorRow: Codable, Equatable, Sendable {
    public enum Gender: String, Codable, Sendable, CaseIterable {
        case woman, man
    }

    public enum Side: String, Codable, Sendable, CaseIterable {
        case left, right, center
    }

    public enum Depth: String, Codable, Sendable, CaseIterable {
        case foreground, background, same
    }

    /// Shot size.
    public enum Shot: String, Codable, Sendable, CaseIterable {
        case closeUp, waistUp, fullBody, wide

        public init(_ framing: ImagePrompt.Framing) {
            switch framing {
            case .closeUp, .detail: self = .closeUp
            case .waistUp: self = .waistUp
            case .fullBody: self = .fullBody
            }
        }

        public var framing: ImagePrompt.Framing {
            switch self {
            case .closeUp: .closeUp
            case .waistUp: .waistUp
            case .fullBody, .wide: .fullBody
            }
        }

        /// One step wider (cropped heads, or a repeat of a tight shot).
        public var wider: Shot {
            switch self {
            case .closeUp: .waistUp
            case .waistUp: .fullBody
            case .fullBody, .wide: .wide
            }
        }

        /// A different shot for the next panel, so two panels in a row don't match.
        public var varied: Shot {
            switch self {
            case .closeUp: .waistUp
            case .waistUp: .fullBody
            case .fullBody: .waistUp
            case .wide: .fullBody
            }
        }

        public var label: String {
            switch self {
            case .closeUp: "close-up"
            case .waistUp: "waist-up"
            case .fullBody: "full body"
            case .wide: "wide"
            }
        }
    }

    public enum Angle: String, Codable, Sendable, CaseIterable {
        case eyeLevel, low, high

        public var label: String {
            switch self {
            case .eyeLevel: "eye level"
            case .low: "low angle"
            case .high: "high angle"
            }
        }
    }

    /// The charge of the scene. Ordered from least to most charged.
    public enum Charge: String, Codable, Sendable, CaseIterable, Comparable {
        case ordinary, romantic, sensual, erotic

        var rank: Int { Self.allCases.firstIndex(of: self) ?? 0 }
        public static func < (a: Charge, b: Charge) -> Bool { a.rank < b.rank }
    }

    /// One person in the frame. `look` is words only (an original fictional adult, never a real person).
    public struct Person: Codable, Equatable, Sendable {
        public var gender: Gender
        public var isHer: Bool
        public var look: String
        public var side: Side
        public var depth: Depth
        /// True for the man who is him (his look from Settings). Optional so older saved rows still decode.
        public var isHim: Bool?

        public init(gender: Gender, isHer: Bool = false, look: String = "", side: Side = .center, depth: Depth = .same,
                    isHim: Bool? = nil) {
            self.gender = gender
            self.isHer = isHer
            self.look = look
            self.side = side
            self.depth = depth
            self.isHim = isHim
        }

        /// Him: an adult man with his look from Settings, which always carries his skin tone (`HisLook.effective`).
        public static func him(look typed: String, side: Side = .center) -> Person {
            Person(gender: .man, look: HisLook.effective(typed), side: side, isHim: true)
        }

        public static func her(look: String = "", side: Side = .center) -> Person {
            Person(gender: .woman, isHer: true, look: look, side: side)
        }
    }

    public struct Camera: Codable, Equatable, Sendable {
        public var shot: Shot
        public var angle: Angle
        public var distance: String

        public init(shot: Shot = .fullBody, angle: Angle = .eyeLevel, distance: String = "") {
            self.shot = shot
            self.angle = angle
            self.distance = distance
        }
    }

    public struct Setting: Codable, Equatable, Sendable {
        public var place: String
        public var time: String
        public var lighting: String

        public init(place: String = "", time: String = "", lighting: String = "") {
            self.place = place
            self.time = time
            self.lighting = lighting
        }
    }

    /// The charge of the scene and the visible cues that carry it (closeness, gaze, touch,
    /// lighting, clothing). A bare mood word is weak for the image model; the cues do the work.
    public struct Tone: Codable, Equatable, Sendable {
        public var charge: Charge
        public var cues: [String]

        public init(charge: Charge = .ordinary, cues: [String] = []) {
            self.charge = charge
            self.cues = cues
        }
    }

    /// What this picture has to show in the story (for the judge and the debug log; not a tag).
    public var beat: String
    public var people: [Person]
    /// Default true: everyone at the same scale and the same distance from the camera.
    public var sameScale: Bool
    public var camera: Camera
    public var setting: Setting
    public var action: String
    public var expression: String
    /// How this shot differs from the one before (so consecutive panels don't repeat).
    public var changeFromLast: String
    public var tone: Tone
    public var mustNotShow: [String]
    /// What the comic judge found wrong on the first try: those tags move to the front on the redraw.
    public var emphasis: [ComicJudge.Aspect]

    public init(beat: String = "", people: [Person] = [.her()], sameScale: Bool = true, camera: Camera = Camera(),
                setting: Setting = Setting(), action: String = "", expression: String = "", changeFromLast: String = "",
                tone: Tone = Tone(), mustNotShow: [String] = [], emphasis: [ComicJudge.Aspect] = []) {
        self.beat = beat
        self.people = people
        self.sameScale = sameScale
        self.camera = camera
        self.setting = setting
        self.action = action
        self.expression = expression
        self.changeFromLast = changeFromLast
        self.tone = tone
        self.mustNotShow = mustNotShow
        self.emphasis = emphasis
    }

    public var women: Int { people.filter { $0.gender == .woman }.count }
    public var men: Int { people.filter { $0.gender == .man }.count }
    public var hasHer: Bool { people.contains(where: \.isHer) }
    /// Him, when he is in the frame.
    public var him: Person? { people.first { $0.isHim == true } }

    /// Every piece of text in the row, for the minor check.
    public var texts: [String] {
        [beat, setting.place, setting.time, setting.lighting, action, expression, changeFromLast, camera.distance]
            + people.map(\.look) + tone.cues
    }
}

public enum DirectorSheet {
    // MARK: The opening: who is in the frame

    /// The first tags of every prompt: her trigger word (when her character model draws her), the
    /// people count and gender tags, and an adult marker. Never empty: a row with nobody in it is
    /// drawn as her alone.
    public static func castTags(_ row: DirectorRow, illustrated: Bool, trigger: String? = nil) -> [String] {
        let women = row.women, men = row.men
        let triggerTag = (row.hasHer ? trigger : nil).map { [$0] } ?? []
        guard women + men > 0 else {
            return castTags(DirectorRow(people: [.her()]), illustrated: illustrated, trigger: trigger)
        }
        // His skin tone goes in the opening whenever he is in the frame, so CLIP's cut never drops it
        // (with it missing, the model picked the man's skin tone itself).
        let hisTone = row.him.flatMap { HisLook.toneTag($0.look) }.map { [$0] } ?? []
        if !illustrated {
            // Photo models read plain words better than count tags.
            switch (women, men) {
            case (1, 0): return triggerTag + ImagePrompt.adultPrefix.components(separatedBy: ", ")
            case (0, 1): return triggerTag + ["adult man", "grown adult"] + hisTone
            case (1, 1): return triggerTag + ["adult woman and adult man", "two adults"] + hisTone
            default: return triggerTag + ["\(women + men) adults", "\(women) women", "\(men) men"].filter { !$0.hasPrefix("0 ") } + hisTone
            }
        }
        func count(_ n: Int, _ one: String, _ many: String) -> String? {
            switch n {
            case 0: nil
            case 1: "1" + one
            case 2...5: "\(n)" + many
            default: "6+" + many
            }
        }
        var tags = triggerTag + [count(women, "girl", "girls"), count(men, "boy", "boys")].compactMap { $0 }
        if women + men == 1 { tags.append("solo") }
        // The adult marker, always.
        switch (women, men) {
        case (_, 0): tags.append(women == 1 ? "adult woman" : "adult women")
        case (0, _): tags.append(men == 1 ? "adult man" : "adult men")
        default: tags.append("adult")
        }
        // Illustrated models lean young: mature tags for whoever is there. Her character model gets her
        // trained age tag instead of "mature female" (never in her captions; it pulls the build heavier).
        if women > 0 { tags.append(triggerTag.isEmpty ? ImagePrompt.illustratedAdultTags : CharacterModel.ageTag) }
        if men > 0 { tags.append("mature male") }
        tags += hisTone
        // Her and a man: "couple" always, so the second person is drawn as a man and not a second her.
        if women == 1 && men == 1 { tags.append("couple") }
        if row.emphasis.contains(.people) || row.emphasis.contains(.gender) {
            if women == 0 && men == 1 { tags.append("male focus") }
        }
        return tags
    }

    // MARK: The blocks after the opening, in priority order

    public static func placementTags(_ row: DirectorRow) -> [String] {
        guard row.people.count > 1 else {
            guard let one = row.people.first, one.side != .center else { return [] }
            return ["\(word(one.gender)) on \(one.side.rawValue)"]
        }
        // Shared scale first (the giant-and-tiny failure), then who is where.
        var tags: [String] = []
        let sameDepth = row.people.allSatisfy { $0.depth == .same }
        if sameDepth { tags.append("side by side") }
        // "same size", never "same scale": image models read "scale" as reptile or fish scales.
        if row.sameScale { tags.append(sameDepth ? "same size" : "correct proportions") }
        for person in row.people where person.side != .center {
            tags.append("\(word(person.gender)) on \(person.side.rawValue)")
        }
        for person in row.people where person.depth != .same {
            tags.append("\(word(person.gender)) in \(person.depth.rawValue)")
        }
        if row.sameScale && sameDepth { tags.append("same distance from camera") }
        return dedupe(tags)
    }

    public static func cameraTags(_ row: DirectorRow) -> [String] {
        var tags: [String]
        switch row.camera.shot {
        case .closeUp: tags = ["close-up"]
        case .waistUp: tags = ["upper body", "waist up"]
        case .fullBody: tags = ["full body"]
        case .wide: tags = ["wide shot", "full body"]
        }
        switch row.camera.angle {
        case .eyeLevel: tags.append("eye level")
        case .low: tags.append("from below")
        case .high: tags.append("from above")
        }
        let distance = row.camera.distance.trimmingCharacters(in: .whitespaces)
        if !distance.isEmpty { tags.append(ImagePrompt.clipWords(distance, budget: 4)) }
        return tags
    }

    public static func actionTags(_ row: DirectorRow) -> [String] {
        [ImagePrompt.clipWords(clean(row.action), budget: 16), ImagePrompt.clipWords(clean(row.expression), budget: 4)]
            .filter { !$0.isEmpty }
    }

    public static func settingTags(_ row: DirectorRow) -> [String] {
        [row.setting.place, row.setting.time, row.setting.lighting].map(clean).filter { !$0.isEmpty }
    }

    /// The tone cues: the row's own visible cues first, then a few defaults for its charge. Mood and
    /// framing words only (closeness, gaze, touch, light, clothing); never anything about age.
    public static func toneTags(_ row: DirectorRow) -> [String] {
        let two = row.people.count > 1
        // The charge word leads, then the row's own cues, then defaults for that charge.
        let lead: [String], defaults: [String]
        switch row.tone.charge {
        case .ordinary: lead = []; defaults = []
        case .romantic: lead = ["romantic"]; defaults = (two ? ["eye contact", "holding hands"] : ["soft smile"]) + ["warm soft light"]
        case .sensual: lead = ["sensual"]; defaults = ["intimate"] + (two ? ["close together", "eye contact"] : ["lingering gaze"]) + ["soft warm light"]
        case .erotic: lead = ["seductive"]; defaults = ["sultry gaze"] + (two ? ["bodies close", "embrace"] : ["inviting pose"]) + ["low warm light"]
        }
        let own = row.tone.cues.map(clean).filter { !$0.isEmpty && !ImagePrompt.mentionsMinor($0) }
        return dedupe(lead + own + defaults)
    }

    public static func lookTags(_ row: DirectorRow, opening: [String]) -> [String] {
        // The opening already has the adult marker and her trigger word.
        let taken = Set(opening.map { $0.lowercased() } + ["adult woman", "adult man", "adult", "grown adult"])
        // Others first: her character model already knows her, so her look is the one to give way.
        let ordered = row.people.filter { !$0.isHer } + row.people.filter(\.isHer)
        return ordered.compactMap { person -> String? in
            let pieces = person.look.split(separator: ",").map { clean(String($0)) }
                .filter { !$0.isEmpty && !taken.contains($0.lowercased()) && !ImagePrompt.mentionsMinor($0) }
            guard !pieces.isEmpty else { return nil }
            // Whole look pieces only. Hers is short (her character model already knows her); others keep a little more.
            var look = ImagePrompt.fit(pieces, budget: person.isHer ? 10 : 12)
            if look.isEmpty { look = ImagePrompt.clipWords(pieces[0], budget: 6) }
            return look.isEmpty ? nil : look
        }
    }

    // MARK: The whole prompt

    /// The blocks in the order they go in. What the judge flagged moves to the front (right after the
    /// opening, which always stays first).
    public enum Block: String, CaseIterable, Sendable {
        case placement, camera, action, setting, tone, looks
    }

    public static func blockOrder(_ row: DirectorRow) -> [Block] {
        var lead: [Block] = []
        for aspect in row.emphasis {
            switch aspect {
            case .scale: lead.append(.placement)
            case .repeatShot, .cropped: lead.append(.camera)
            case .tone: lead.append(.tone)
            case .people, .gender: lead.append(.looks)
            case .garbled, .text: break
            }
        }
        var order: [Block] = []
        for block in lead + Block.allCases where !order.contains(block) { order.append(block) }
        return order
    }

    /// The prompt for a row: the opening, then placement and scale, camera, action, setting, tone
    /// cues, looks and style, each capped so the cut always falls on the style. Within CLIP's budget.
    public static func prompt(_ row: DirectorRow, illustrated: Bool, trigger: String? = nil, style: String) -> String {
        let opening = castTags(row, illustrated: illustrated, trigger: trigger)
        var parts = opening
        func used() -> Int { ImagePrompt.clipCount(parts.joined(separator: ", ")) }
        func add(_ tags: [String], cap: Int) {
            let room = min(cap, ImagePrompt.clipBudget - used() - 1)
            guard room > 1 else { return }
            let piece = ImagePrompt.fit(tags.filter { !$0.isEmpty }, budget: room)
            if !piece.isEmpty { parts.append(piece) }
        }
        for block in blockOrder(row) {
            switch block {
            case .placement: add(placementTags(row), cap: 14)
            case .camera: add(cameraTags(row), cap: 8)
            case .action: add(actionTags(row), cap: 18)
            case .setting: add(settingTags(row), cap: 12)
            case .tone: add(toneTags(row), cap: 14)
            case .looks: add(lookTags(row, opening: opening), cap: 20)
            }
        }
        let styleTerms = style.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        add(styleTerms, cap: ImagePrompt.clipBudget)
        return parts.joined(separator: ", ")
    }

    /// Extra negative terms for a row: wrong people count, wrong sizes (with more than one person), text
    /// and crops. They go after the minor terms (which always stay first) in `ImagePrompt.negative`. `holdOrdinary`
    /// (comic panels) keeps an ordinary scene from being pulled toward a charged one; chat photos
    /// leave that to her own words.
    public static func negativeTerms(_ row: DirectorRow, holdOrdinary: Bool = false) -> [String] {
        // The count first (for her alone, the terms against a second woman lead), then the scale terms,
        // which only matter with more than one person in the frame.
        var terms: [String] = []
        if row.emphasis.contains(.text) { terms += ["text", "speech bubble"] }
        // He is the only man in the frame: nothing against his own skin tone gets through (they lead the count slot).
        if let him = row.him, row.men == 1 { terms += HisLook.negativeTerms(him.look) }
        switch (row.women, row.men) {
        case (1, 0): terms += ["2girls", "multiple girls", "1boy"]
        case (0, 1): terms += ["1girl", "female", "2boys", "multiple boys"]
        case (1, 1): terms += ["2girls", "2boys", "solo"]
        default: break
        }
        terms.append("extra person")
        if row.people.count > 1 { terms += ["size difference", "giantess", "miniature person"] }
        terms += ["cropped", "text"]
        // Speech bubbles only come up in comic panels.
        if holdOrdinary { terms.append("speech bubble") }
        if holdOrdinary, row.tone.charge == .ordinary { terms.append("suggestive") }
        terms += row.mustNotShow.map(clean).filter { !$0.isEmpty && !ImagePrompt.mentionsMinor($0) }
        return dedupe(terms)
    }

    // MARK: Rows for chat photos and caption pictures

    /// Words that put an original adult man in a chat photo or caption picture. Only plain words for
    /// a man; "him" alone isn't enough (she's sending the photo to him).
    static let manPattern = "\\b(a|the|with a|with the|another)\\s+(man|guy|gentleman)\\b|\\b(her|my|a)\\s+(boyfriend|husband|partner|date)\\b|\\b1boy\\b"
    static let tonePatterns: [(DirectorRow.Charge, String)] = [
        (.erotic, "\\b(erotic|seductive|sultry|steamy)\\b"),
        (.sensual, "\\b(sensual|intimate|alluring|sexy)\\b"),
        (.romantic, "\\b(romantic|date night|candle ?lit|candlelight|tender)\\b"),
    ]

    /// The charge named in the text, if any.
    public static func charge(in text: String) -> DirectorRow.Charge? {
        let lower = text.lowercased()
        return tonePatterns.first { lower.range(of: $0.1, options: .regularExpression) != nil }?.0
    }

    /// The row for a chat photo or a caption picture: her alone (unless the words put an original
    /// adult man in it), the framing from the request, an angle if he named one, and the tone if the
    /// words carry one. Her look comes from the image prompt as before.
    public static func photoRow(scene: String, request: String?, framing: ImagePrompt.Framing, hisLook: String = "") -> DirectorRow {
        let text = (request ?? "") + " " + scene
        let lower = text.lowercased()
        var people: [DirectorRow.Person] = [.her()]
        if lower.range(of: manPattern, options: .regularExpression) != nil {
            people = [.her(side: .left), .him(look: hisLook, side: .right)]
        }
        var angle = DirectorRow.Angle.eyeLevel
        if lower.range(of: "\\b(from below|low angle|low camera)\\b", options: .regularExpression) != nil { angle = .low }
        if lower.range(of: "\\b(from above|high angle|overhead)\\b", options: .regularExpression) != nil { angle = .high }
        return DirectorRow(beat: scene, people: people, camera: .init(shot: .init(framing), angle: angle),
                           tone: .init(charge: charge(in: text) ?? .ordinary))
    }

    // MARK: Rows for comic panels

    /// The comic script's direction fields for one panel turned into a row. Missing fields get the
    /// defaults: her on the left, others on the right, same scale, eye level. She stars in every comic,
    /// so every panel has her in it, even when the script's PEOPLE leaves her out.
    public static func panelRow(_ panel: Comics.Panel, others: [Comics.Character], herName: String,
                                herLook: String = "", previous: DirectorRow? = nil, hisLook: String = "") -> DirectorRow {
        let d = panel.direction?.current(for: panel.scene) ?? Comics.PanelDirection()
        let present = Comics.present(in: panel, others: others)
            + others.filter { c in !c.name.isEmpty && d.people.localizedCaseInsensitiveContains(c.name) }
        var cast: [Comics.Character] = []
        for c in present where !cast.contains(where: { $0.id == c.id }) { cast.append(c) }
        // She is the lead: in the cast of every panel.
        var people: [DirectorRow.Person] = [.her(look: herLook)]
        for c in cast.prefix(2) {
            people.append(DirectorRow.Person(gender: c.gender ?? Comics.inferGender(c.look), look: c.look))
        }
        // He isn't one of the cast, but the script names him: he is an adult man in the frame (with his own look
        // from Settings), not a word the image model draws as an object.
        let hisName = ImagePrompt.hisName
        let namesHim = [panel.scene, panel.speaker, d.people, d.action].contains { $0.range(of: "\\b\(hisName)\\b", options: [.regularExpression, .caseInsensitive]) != nil }
        if namesHim, people.count < 3, !cast.contains(where: { $0.name.caseInsensitiveCompare(hisName) == .orderedSame }) {
            people.append(.him(look: hisLook))
        }
        placePeople(&people, placement: d.placement, others: cast, herName: herName)

        var camera = DirectorRow.Camera(shot: .init(panel.framing), angle: angle(d.camera) ?? .eyeLevel)
        if d.camera.lowercased().contains("wide") { camera.shot = .wide }
        var change = d.change
        if let previous, previous.camera.shot == camera.shot, previous.camera.angle == camera.angle {
            // Never the same shot twice in a row: the shot size changes.
            camera.shot = camera.shot.varied
            change = change.isEmpty ? "\(camera.shot.label) after a \(previous.camera.shot.label) panel" : change
        }

        let action = gendered(d.action.isEmpty ? panel.scene : d.action, others: cast, herName: herName)
        let (charge, cues) = tone(d.tone)
        var notShown = d.not.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        notShown = notShown.filter { !ImagePrompt.mentionsMinor($0) }
        return DirectorRow(beat: gendered(panel.scene, others: cast, herName: herName), people: people,
                           sameScale: !d.placement.lowercased().contains("background") && !d.placement.lowercased().contains("foreground"),
                           camera: camera, setting: setting(d.setting), action: action,
                           changeFromLast: change, tone: .init(charge: charge, cues: cues), mustNotShow: notShown)
    }

    /// Rows for a run of panels in reading order, each knowing the one before it.
    public static func panelRows(_ panels: [Comics.Panel], others: [Comics.Character], herName: String, herLook: String = "",
                                 before: DirectorRow? = nil, hisLook: String = "") -> [DirectorRow] {
        var rows: [DirectorRow] = []
        var last = before
        for panel in panels {
            let row = panelRow(panel, others: others, herName: herName, herLook: herLook, previous: last, hisLook: hisLook)
            rows.append(row)
            last = row
        }
        return rows
    }

    /// The cover: her and the cast (up to two others), full body, side by side.
    public static func coverRow(scene: String, others: [Comics.Character], herLook: String = "") -> DirectorRow {
        var people: [DirectorRow.Person] = [.her(look: herLook)]
        for c in others.prefix(2) { people.append(.init(gender: c.gender ?? Comics.inferGender(c.look), look: c.look)) }
        placePeople(&people, placement: "", others: [], herName: "")
        return DirectorRow(beat: scene, people: people, camera: .init(shot: .fullBody), action: scene,
                           mustNotShow: ["title text", "logo"])
    }

    // MARK: Helpers

    /// The sheet's own fixed tags. Hearts never turn them into favored words or soft negatives
    /// (a "1boy" from a deleted photo must never become a negative, nor her trigger word).
    public static let fixedTags: Set<String> = [
        CharacterModel.trigger, "1girl", "1boy", "solo", "adult", "adult woman", "adult man", "adult women", "adult men",
        "mature female", "mature male", "grown adult", "adult woman and adult man", "two adults", "couple", "male focus",
        "side by side", "same size", "same scale", "correct proportions", "same distance from camera", "eye level", "from below",
        "from above", "romantic", "sensual", "intimate", "seductive",
    ]

    /// Count tags ("2girls", "3 adults") and placement tags ("man on left", "woman in background").
    public static func isDirectorTag(_ piece: String) -> Bool {
        let lower = piece.lowercased()
        return fixedTags.contains(lower)
            || lower.range(of: "^\\d+\\+?\\s?(girls?|boys?|adults|women|men)$", options: .regularExpression) != nil
            || lower.range(of: "^(woman|man) (on (left|right)|in (foreground|background))$", options: .regularExpression) != nil
    }

    static func placePeople(_ people: inout [DirectorRow.Person], placement: String, others: [Comics.Character], herName: String) {
        guard people.count > 1 else { return }
        let lower = placement.lowercased()
        // Default: her on the left, the next person on the right, a third in the middle.
        let defaults: [DirectorRow.Side] = [.left, .right, .center]
        for i in people.indices { people[i].side = defaults[min(i, defaults.count - 1)] }
        // "NAME_B on the left", "she is on the right", "he is in the background".
        for i in people.indices {
            let names: [String]
            if people[i].isHer {
                names = (herName.isEmpty ? [] : [herName.lowercased()]) + ["you", "she", "her"]
            } else {
                let otherIndex = people[..<i].filter { !$0.isHer }.count
                let c = otherIndex < others.count ? others[otherIndex] : nil
                names = (c.map { [$0.name.lowercased()] } ?? []) + (people[i].gender == .man ? ["he", "him", "the man"] : ["the woman"])
            }
            for name in names where !name.isEmpty {
                let escaped = NSRegularExpression.escapedPattern(for: name)
                func near(_ word: String) -> Bool {
                    lower.range(of: "\\b\(escaped)\\b[^,;.]{0,20}\\b\(word)\\b", options: .regularExpression) != nil
                }
                if near("left") { people[i].side = .left }
                if near("right") { people[i].side = .right }
                if near("background") { people[i].depth = .background }
                if near("foreground") { people[i].depth = .foreground }
            }
        }
    }

    static func angle(_ text: String) -> DirectorRow.Angle? {
        let lower = text.lowercased()
        if lower.range(of: "\\b(low|from below|worm)\\b", options: .regularExpression) != nil { return .low }
        if lower.range(of: "\\b(high|from above|overhead|bird)\\b", options: .regularExpression) != nil { return .high }
        if lower.range(of: "\\beye[ -]?level\\b", options: .regularExpression) != nil { return .eyeLevel }
        return nil
    }

    /// "romantic; close together, eye contact" -> (.romantic, ["close together", "eye contact"]).
    static func tone(_ text: String) -> (DirectorRow.Charge, [String]) {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return (.ordinary, []) }
        let lower = trimmed.lowercased()
        let named = DirectorRow.Charge.allCases.reversed().first { lower.range(of: "\\b\($0.rawValue)\\b", options: .regularExpression) != nil }
        let charge = named ?? charge(in: trimmed) ?? .ordinary
        var rest = trimmed
        if let named, let range = rest.range(of: named.rawValue, options: .caseInsensitive) { rest.removeSubrange(range) }
        let cues = rest.split(whereSeparator: { ",;".contains($0) })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " -:.")) }
            .filter { !$0.isEmpty && $0.lowercased() != "none" }
        return (charge, Array(cues.prefix(6)))
    }

    /// "a quiet cafe, evening, warm lamplight" -> place, time, lighting.
    static func setting(_ text: String) -> DirectorRow.Setting {
        let pieces = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var setting = DirectorRow.Setting()
        var rest: [String] = []
        for piece in pieces {
            let lower = piece.lowercased()
            if setting.time.isEmpty, lower.range(of: "\\b(morning|noon|afternoon|evening|night|dusk|dawn|sunset|sunrise|midnight|day|daytime)\\b", options: .regularExpression) != nil {
                setting.time = piece
            } else if setting.lighting.isEmpty, lower.range(of: "\\b(light|lighting|lit|glow|shadow|shadows|sunlight|daylight|lamplight|neon|candle)\\w*", options: .regularExpression) != nil {
                setting.lighting = piece
            } else {
                rest.append(piece)
            }
        }
        setting.place = rest.joined(separator: ", ")
        return setting
    }

    /// The scene with each cast member's name replaced by "the man" or "the woman", and her name by
    /// "she", so the image model never gets a bare name and never loses a gender.
    public static func gendered(_ text: String, others: [Comics.Character], herName: String) -> String {
        var t = text
        for c in others where !c.name.isEmpty {
            let word = (c.gender ?? Comics.inferGender(c.look)) == .man ? "the man" : "the woman"
            t = t.replacingOccurrences(of: "\\b\(NSRegularExpression.escapedPattern(for: c.name))\\b", with: word,
                                       options: [.regularExpression, .caseInsensitive])
        }
        if !herName.isEmpty {
            t = t.replacingOccurrences(of: "\\b\(NSRegularExpression.escapedPattern(for: herName))\\b", with: "she",
                                       options: [.regularExpression, .caseInsensitive])
        }
        return t
    }

    static func word(_ gender: DirectorRow.Gender) -> String { gender == .man ? "man" : "woman" }

    static func clean(_ text: String) -> String {
        ImagePrompt.withoutText(text).trimmingCharacters(in: CharacterSet(charactersIn: " ,.;"))
    }

    static func dedupe(_ tags: [String]) -> [String] {
        var seen: Set<String> = []
        return tags.filter { seen.insert($0.lowercased()).inserted }
    }

    /// A short, readable summary of a row for the debug log (never shown in the chat).
    public static func summary(_ row: DirectorRow) -> String {
        let who = row.people.map { ($0.isHer ? "her" : $0.gender.rawValue) + "@" + $0.side.rawValue }.joined(separator: " + ")
        return "\(who); \(row.camera.shot.label), \(row.camera.angle.label); tone \(row.tone.charge.rawValue)"
            + (row.changeFromLast.isEmpty ? "" : "; change: \(row.changeFromLast)")
    }
}
