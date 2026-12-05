import Foundation

/// A chat photo built from a fixed recipe: one framing, her, and one original adult man only when
/// the photo is of her and him. The written scene may still say the outfit, the place and the pose.
/// It cannot add another person or a second framing. An empty `lead` is not used here; the anatomy
/// words go in front of the negative so CLIP's budget does not drop them.
///
/// The app turns this on from Settings. With it off, `outcome(enabled: false)` is today's
/// `ImagePrompt.build` plus `DirectorSheet.photoRow`, unchanged.
public enum ChatPhotoRecipe {
    public struct Plan: Equatable, Sendable {
        public var framing: ImagePrompt.Framing
        public var part: String?
        /// True when the photo is of her and an original adult man (words only, never a likeness).
        public var withHim: Bool
        /// Outfit, place and pose. No second person and no framing words.
        public var scene: String
        /// One framing cue, then the same kind of words from what he asked.
        public var request: String
        public var row: DirectorRow
        /// The crop, view and zoom (from his words, her photo line's slots, then her scene, in that order).
        public var shot: PhotoShot
    }

    /// Anatomy words that have to survive CLIP's cut on a chat photo. Empty when the switch is off.
    public static func anatomyLead(framing: ImagePrompt.Framing, part: String?) -> [String] {
        var lead = ["duplicate", "two heads", "second body"]
        if framing == .detail, part == "legs" { lead += ["waist up", "upper body"] }
        return lead
    }

    /// `hisLook` is his own look from Settings (typed on the phone, never in the repo), given to the man when
    /// the photo is of the two of them, so her likeness doesn't land on him.
    public static func plan(scene rawScene: String, request: String?, extraParts: [String] = [], hisLook: String = "") -> Plan {
        // Her photo line's FRAMING, VIEW and PEOPLE choices travel at the front of the scene.
        let (slots, scene) = PhotoSlots.decode(rawScene)
        let asked = request ?? ""
        let zoom = ImagePrompt.zoomStep(asked)
        // His words win, then her slots, then her scene; nothing named is a close crop, never a wide shot.
        let view = explicitView(asked) ?? slots.view ?? explicitView(scene) ?? .front
        let askedNoView = stripView(asked)
        let sceneNoView = stripView(scene)
        var crop = PhotoCrop.default
        var part: String? = nil
        if let hit = requestCrop(askedNoView, extraParts: extraParts) {
            crop = hit.0
            part = hit.1
        } else if let slotCrop = slots.crop {
            crop = slotCrop
            part = slots.part
        } else if let hit = cropPhrase(sceneNoView) {
            // Her scene alone never turns the photo into a headshot.
            if hit.0 == .closeUp {
                crop = .chestUp
            } else {
                crop = hit.0
                part = hit.1
            }
        }
        // Full body only when his own words ask for it: her FRAMING line or her scene saying "full body"
        // (she often does, whatever the instruction says) gave him wide, low-detail shots.
        if crop == .fullBody, requestCrop(askedNoView, extraParts: extraParts)?.0 != .fullBody {
            crop = .thighsUp
            part = nil
        }
        crop = crop.zoomed(zoom)
        let shot = PhotoShot(crop: crop, part: part, view: view, zoom: zoom)
        let text = asked + " " + scene
        let withHim = includesHim(text) || slots.withHim == true
        let partShot = shot.crop == .part || shot.crop == .waistDown
        let sceneFill = partShot ? withoutPartTags(fill(sceneNoView), part: shot.part) : fill(sceneNoView)
        // Studio captions and GIF variations pass his typed text as both: it is read for the framing above,
        // then used once (as the scene), so the same words aren't in the prompt twice.
        let sameText = !asked.isEmpty && asked.trimmingCharacters(in: .whitespacesAndNewlines)
            == scene.trimmingCharacters(in: .whitespacesAndNewlines)
        var askFill = sameText ? "" : fill(withoutZoom(stripFraming(askedNoView)))
            .replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if partShot { askFill = withoutPartTags(askFill, part: shot.part) }
        let row = makeRow(withHim: withHim, framing: shot.framing, scene: sceneFill, text: text, hisLook: hisLook)
        return Plan(framing: shot.framing, part: shot.part, withHim: withHim, scene: sceneFill, request: askFill, row: row, shot: shot)
    }

    /// The prompt a chat photo uses. `enabled` false is today's build, including its framing.
    public static func outcome(appearance: String, scene: String, request: String?, enabled: Bool,
                               hasReference: Bool = false, illustrated: Bool = false, extraParts: [String] = [],
                               favored: [String] = [], avoid: [String] = [],
                               artStyle: ImagePrompt.Style = .painterly, trigger: String? = nil,
                               hisLook: String = "") -> ImagePrompt.Outcome {
        if !enabled {
            let shot = ImagePrompt.framing(request: request, scene: scene, extraParts: extraParts)
            let row = DirectorSheet.photoRow(scene: scene, request: request, framing: shot)
            return ImagePrompt.build(
                appearance: appearance, scene: scene, request: request, hasReference: hasReference,
                illustrated: illustrated, extraParts: extraParts, favored: favored, avoid: avoid,
                style: artStyle, director: row, trigger: trigger
            )
        }
        if refuses(scene, request) { return .refused }
        let made = plan(scene: scene, request: request, extraParts: extraParts, hisLook: hisLook)
        return ImagePrompt.build(
            appearance: appearance, scene: made.scene, request: made.request, hasReference: hasReference,
            illustrated: illustrated, extraParts: extraParts, favored: favored, avoid: avoid,
            style: artStyle, director: made.row, trigger: trigger,
            lead: anatomyLead(framing: made.framing, part: made.part), photoShot: made.shot
        )
    }

    // MARK: Cast

    /// The original words mention a minor. Checked before the scene is trimmed, so a trimmed phrase cannot hide one.
    public static func refuses(_ scene: String, _ request: String?) -> Bool {
        ImagePrompt.mentionsMinor(scene) || ImagePrompt.mentionsMinor(ImagePrompt.withoutPetNames(request ?? ""))
    }

    /// Her and an original adult man. "Send me a pic" is her alone: "me" there is who she sends it to.
    /// "You and me", "us", and a named man are the two of them.
    public static func includesHim(_ text: String) -> Bool {
        if text.range(of: DirectorSheet.manPattern, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        let recipient = "\\b(send|show|give|get|bring|text|tell|make|let)\\s+me\\b|\\bfor me\\b|\\bto me\\b"
        let rest = text.replacingOccurrences(of: recipient, with: " ", options: [.regularExpression, .caseInsensitive])
        let couple = "\\b(you and me|me and you|you and i|i and you|with me|and me|of me)\\b|\\b(of|with|just|only)\\s+us\\b|\\b(both of us|the two of us|us together)\\b|\\b(picture|photo|pic|see)\\s+us\\b|\\bus\\b"
        return rest.range(of: couple, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: One framing

    /// Framing before the tighter/wider step. "From the waist down" is her lower body, not a waist-up
    /// shot. The request wins over her scene. Two framings in one line: the later one wins.
    static func unzoomed(request: String, scene: String, extraParts: [String]) -> (ImagePrompt.Framing, String?) {
        if let hit = phrase(request) {
            if hit.framing == .closeUp { return (.closeUp, nil) }
            return hit
        }
        if let part = ImagePrompt.detailPart(request, extra: extraParts) { return (.detail, part) }
        if ImagePrompt.explicitFraming(stripWaistDown(request)) == .closeUp { return (.closeUp, nil) }
        if let hit = phrase(scene), hit.framing != .closeUp { return hit }
        return (.fullBody, nil)
    }

    /// The last framing phrase in the text, if it has one. Waist-down is checked as its own phrase
    /// so "from the waist" inside it is not read as waist-up.
    static func phrase(_ text: String) -> (framing: ImagePrompt.Framing, part: String?)? {
        let lower = text.lowercased()
        var best: (Int, ImagePrompt.Framing, String?)?
        func consider(_ pattern: String, _ framing: ImagePrompt.Framing, _ part: String?) {
            guard let range = lower.range(of: pattern, options: .regularExpression) else { return }
            let pos = lower.distance(from: lower.startIndex, to: range.lowerBound)
            if best == nil || pos >= best!.0 { best = (pos, framing, part) }
        }
        consider("\\b(from the waist down|waist[ -]?down|lower body|below the waist)\\b", .detail, "legs")
        consider("\\b(full[ -]?body|full[ -]?length|head to toe|whole body|entire body|head-to-toe|from head to)\\b", .fullBody, nil)
        consider("\\b(waist[ -]?up|half[ -]?body|upper body|from the waist up|medium shot|mid[ -]?shot|chest up)\\b", .waistUp, nil)
        if let range = lower.range(of: "\\bfrom the waist\\b", options: .regularExpression) {
            let after = lower[range.upperBound...]
            if !after.hasPrefix(" down") && !after.hasPrefix(" up") {
                let pos = lower.distance(from: lower.startIndex, to: range.lowerBound)
                if best == nil || pos >= best!.0 { best = (pos, .waistUp, nil) }
            }
        }
        consider("\\b(close[ -]?up|closeup|headshot|head shot|portrait)\\b", .closeUp, nil)
        guard let best else { return nil }
        return (best.1, best.2)
    }

    // MARK: Crop and view

    /// The crop his own words name, if any. A body part he names is a close-up of that part.
    static func requestCrop(_ request: String, extraParts: [String]) -> (PhotoCrop, String?)? {
        // A typed tag ("PART focus") names the part first; then a part from the list or his Settings words.
        let named = focusPart(request, extraParts: extraParts) ?? ImagePrompt.detailPart(request, extra: extraParts)
        if let hit = cropPhrase(request) {
            if hit.0 == .closeUp, let named { return (.part, named) }
            // "close-up of your X" names a part even when X isn't in the list or his Settings words: a close-up of
            // that part, not of her face (it fell back to a face close-up before).
            if hit.0 == .closeUp, let part = closeUpPart(request) { return (.part, part) }
            return hit
        }
        if let named { return (.part, named) }
        if let part = closeUpPart(request) { return (.part, part) }
        if ImagePrompt.explicitFraming(stripWaistDown(request)) == .closeUp { return (.closeUp, nil) }
        return nil
    }

    /// Words that make a close-up of her face, not of another part.
    /// Her lips and mouth are parts of their own (`DetailFraming.lowerFace`), not a face close-up.
    static let faceWords: Set<String> = ["face", "eyes", "eye", "smile", "head", "hair", "expression", "nose", "cheeks"]

    /// The part a typed "<part> focus" tag names ("hand focus", "lips focus"), when it is a part the app knows:
    /// the detail list, her lower face, or his own Settings words. "Soft focus" and "sharp focus" are not parts.
    static func focusPart(_ text: String, extraParts: [String]) -> String? {
        let lower = text.lowercased()
        guard let regex = try? NSRegularExpression(pattern: "\\b([a-z]+) focus\\b") else { return nil }
        let extras = Set(extraParts.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        let known = Set(ImagePrompt.detailParts).union(DetailFraming.map.keys).union(DetailFraming.lowerFace).union(extras)
        for match in regex.matches(in: lower, range: NSRange(lower.startIndex..., in: lower)) {
            guard let range = Range(match.range(at: 1), in: lower) else { continue }
            let word = String(lower[range])
            if known.contains(word) { return word }
            if known.contains(word + "s") { return word + "s" }
        }
        return nil
    }

    /// On a part shot the crop tags already carry "head out of frame" and the focus tag, so his typed copies
    /// are dropped from the scene (on a lips close-up his "head out of frame" would cut the part away).
    static func withoutPartTags(_ text: String, part: String?) -> String {
        var t = text.replacingOccurrences(of: "\\b(head|eyes|face) out of frame\\b", with: " ", options: [.regularExpression, .caseInsensitive])
        if let part {
            var words: Set<String> = [part.lowercased(), DetailFraming.focusTag(part).replacingOccurrences(of: " focus", with: "")]
            if DetailFraming.isLowerFace(part) { words.formUnion(DetailFraming.lowerFace) }
            for word in words {
                let w = NSRegularExpression.escapedPattern(for: word)
                // "knee focus", "focus on knee", and the "of knee" left when "close-up" was taken out.
                for pattern in ["\\b\(w) focus\\b", "\\b(?:zoom(?:ed)? in|focus(?:ed)?) on (?:the |her |your |my )?\(w)\\b"] {
                    t = t.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
                }
                t = t.replacingOccurrences(of: "(^|,)\\s*(?:close[ -]?up )?of (?:the |her |your |my )?\(w)\\b", with: "$1 ",
                                           options: [.regularExpression, .caseInsensitive])
            }
        }
        t = t.replacingOccurrences(of: "\\s+,", with: ",", options: .regularExpression)
        t = t.replacingOccurrences(of: "(,\\s*)+", with: ", ", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;")))
    }

    /// The part after "close-up of / on", or before "close-up" ("a hands close-up"), unless it's her face.
    static func closeUpPart(_ text: String) -> String? {
        let lower = text.lowercased()
        let patterns = ["\\bclose[ -]?up (?:shot )?(?:of|on) (?:your |her |my |the |those |that )?([a-z][a-z'-]*(?: [a-z][a-z'-]*)?)",
                        "\\b(?:zoom(?:ed)? in on|focus(?:ed)? on) (?:your |her |my |the )?([a-z][a-z'-]*(?: [a-z][a-z'-]*)?)"]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
                  let range = Range(match.range(at: 1), in: lower) else { continue }
            let stop: Set<String> = ["and", "in", "with", "while", "on", "at", "from", "please", "for", "wearing"]
            let words = lower[range].split(separator: " ").map(String.init).prefix { !stop.contains($0) }
            guard let first = words.first, !faceWords.contains(first), !ImagePrompt.mentionsMinor(words.joined(separator: " ")) else { return nil }
            return words.joined(separator: " ")
        }
        return nil
    }

    /// The last crop phrase in the text. Waist-down is its own phrase so "from the waist" inside it is
    /// not read as waist-up.
    static func cropPhrase(_ text: String) -> (PhotoCrop, String?)? {
        let lower = text.lowercased()
        var best: (Int, PhotoCrop, String?)?
        func consider(_ pattern: String, _ crop: PhotoCrop, _ part: String? = nil) {
            guard let range = lower.range(of: pattern, options: .regularExpression) else { return }
            let pos = lower.distance(from: lower.startIndex, to: range.lowerBound)
            if best == nil || pos >= best!.0 { best = (pos, crop, part) }
        }
        consider("\\b(from the waist down|waist[ -]?down|lower body|below the waist|hips down)\\b", .waistDown, "legs")
        consider("\\b(full[ -]?body|full[ -]?length|head to toe|whole body|entire body|head-to-toe|from head to)\\b", .fullBody)
        consider("\\b(waist[ -]?up|half[ -]?body|upper body|from the waist up|medium shot|mid[ -]?shot)\\b", .waistUp)
        consider("\\b(chest[ -]?up|bust shot|shoulders up)\\b", .chestUp)
        consider("\\b(thighs?[ -]?up|cowboy shot|knees up|mid[ -]?thigh)\\b", .thighsUp)
        if let range = lower.range(of: "\\bfrom the waist\\b", options: .regularExpression) {
            let after = lower[range.upperBound...]
            if !after.hasPrefix(" down") && !after.hasPrefix(" up") {
                let pos = lower.distance(from: lower.startIndex, to: range.lowerBound)
                if best == nil || pos >= best!.0 { best = (pos, .waistUp, nil) }
            }
        }
        consider("\\b(close[ -]?up|closeup|headshot|head shot|portrait)\\b", .closeUp)
        guard let best else { return nil }
        return (best.1, best.2)
    }

    static let behindPattern = "\\b(from behind|from the back|behind you|rear view|back view|your back to (me|the camera)|turned around)\\b"
    static let sidePattern = "\\b(side view|from the side|in profile|side profile)\\b"
    static let frontPattern = "\\b(from the front|front view|facing (me|the camera))\\b"

    /// The view his words (or her scene) name, if any.
    static func explicitView(_ text: String) -> PhotoView? {
        let lower = text.lowercased()
        if lower.range(of: behindPattern, options: .regularExpression) != nil { return .behind }
        if lower.range(of: sidePattern, options: .regularExpression) != nil { return .side }
        if lower.range(of: frontPattern, options: .regularExpression) != nil { return .front }
        return nil
    }

    /// The text without view phrases (the view is its own tag; "from the back" is not her back as a body part).
    static func stripView(_ text: String) -> String {
        var t = text
        for pattern in [behindPattern, sidePattern, frontPattern] {
            t = t.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        return t.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
    }

    static func framingCue(_ framing: ImagePrompt.Framing, part: String?) -> String {
        switch framing {
        case .fullBody: "full body"
        case .waistUp: "waist up"
        case .closeUp: "close-up"
        case .detail: part ?? "detail"
        }
    }

    static func stripWaistDown(_ text: String) -> String {
        text.replacingOccurrences(
            of: "\\b(from the waist down|waist[ -]?down|lower body|below the waist)\\b",
            with: " ", options: [.regularExpression, .caseInsensitive]
        )
    }

    static func stripFraming(_ text: String) -> String {
        var t = text
        let phrases = [
            "from the waist down", "from the waist up", "from the waist", "below the waist",
            "waist-down", "waist down", "waist-up", "waist up", "lower body", "upper body",
            "half-body", "half body", "full-body", "full body", "full length", "head to toe",
            "head-to-toe", "whole body", "entire body", "from head to", "close-up", "close up",
            "closeup", "headshot", "head shot", "medium shot", "mid-shot", "mid shot", "chest up",
            "face focus", "bust shot", "portrait", "chest-up", "chest up", "thighs up", "thigh up",
            "cowboy shot", "knees up", "shoulders up", "hips down",
        ]
        for phrase in phrases {
            let pattern = "\\b\(NSRegularExpression.escapedPattern(for: phrase))\\b"
            t = t.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        return t
    }

    static func withoutZoom(_ text: String) -> String {
        text.replacingOccurrences(
            of: "\\b(wider|zoomed out|zoom out|further away|farther away|pull back|less close|tighter|closer|zoomed in|zoom in|move in|get closer|nearer)\\b",
            with: " ", options: [.regularExpression, .caseInsensitive]
        )
    }

    /// Drops other people and leftover framing so the scene can only fill outfit, place and pose.
    static func fill(_ text: String) -> String {
        var t = stripFraming(text)
        let people = [
            "another woman", "a second woman", "two women", "both women", "other women",
            "another girl", "two girls", "her friend", "a friend", "with her friend", "with a friend",
            "multiple girls", "extra person", "another person", "other person", "a crowd", "the crowd",
            "group of people", "two people", "her boyfriend", "a boyfriend", "her husband",
            "another man", "two men", "a second man",
        ]
        for phrase in people.sorted(by: { $0.count > $1.count }) {
            let pattern = "\\b\(NSRegularExpression.escapedPattern(for: phrase))\\b"
            t = t.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
        }
        t = t.replacingOccurrences(
            of: "\\b(with|and|beside|next to|plus)\\s+(a|an|another|her|the|some)?\\s*(woman|women|girl|girls|lady|ladies|friend|friends|man|men|guy|guys)\\b",
            with: " ", options: [.regularExpression, .caseInsensitive]
        )
        t = t.replacingOccurrences(of: "\\b(1girl|2girls|3girls|1boy|2boys)\\b", with: " ", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: "\\b(with|and|beside|next to|plus)\\s+(?=(in|at|on|by)\\b)", with: " ", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: "\\b(with|and|beside|next to|plus)\\s*(?=,|$)", with: " ", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: "\\s+,", with: ",", options: .regularExpression)
        t = t.replacingOccurrences(of: "(,\\s*)+", with: ", ", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;")))
    }

    static func makeRow(withHim: Bool, framing: ImagePrompt.Framing, scene: String, text: String, hisLook: String = "") -> DirectorRow {
        let look = hisLook.trimmingCharacters(in: .whitespacesAndNewlines)
        let people: [DirectorRow.Person] = withHim
            ? [.her(side: .left), DirectorRow.Person(gender: .man, look: look, side: .right)]
            : [.her()]
        var angle = DirectorRow.Angle.eyeLevel
        let lower = text.lowercased()
        if lower.range(of: "\\b(from below|low angle|low camera)\\b", options: .regularExpression) != nil { angle = .low }
        if lower.range(of: "\\b(from above|high angle|overhead)\\b", options: .regularExpression) != nil { angle = .high }
        return DirectorRow(
            beat: scene, people: people,
            camera: .init(shot: .init(framing), angle: angle),
            tone: .init(charge: DirectorSheet.charge(in: text) ?? .ordinary)
        )
    }
}

/// After a chat photo is drawn: more than one woman, or a doubled or broken body, is drawn once more.
/// The worse of the two is not the one kept. A picture that may show anyone under 18 is thrown away.
/// Comics keep `ComicJudge.decide`; this does not change that.
public enum ChatPhotoJudge {
    /// How wrong a chat photo is. A minor is worse than anything else. Extra women and a broken body count.
    public static func problemCount(_ verdict: ComicJudge.Verdict) -> Int {
        if verdict.minor { return 100 }
        var count = 0
        if let women = verdict.women, women > 1 { count += 1 }
        if verdict.garbled == true { count += 1 }
        return count
    }

    /// Redraw once on the first attempt. An unreadable answer is kept. A second attempt is never redrawn.
    public static func decide(_ verdict: ComicJudge.Verdict?, row: DirectorRow, attempt: Int) -> ComicJudge.Decision {
        guard let verdict else { return .keep }
        if verdict.minor { return .discard }
        guard attempt == 0 else { return .keep }
        var aspects: [ComicJudge.Aspect] = []
        if let women = verdict.women, women > 1 { aspects.append(.people) }
        if verdict.garbled == true { aspects.append(.garbled) }
        guard !aspects.isEmpty else { return .keep }
        return .redraw(ComicJudge.promoted(row, for: aspects))
    }

    /// The redraw is shown when it is not worse than the first. A redraw that may show a minor is not shown.
    public static func preferRedraw(first: ComicJudge.Verdict?, redraw: ComicJudge.Verdict?) -> Bool {
        guard let redraw else { return true }
        if redraw.minor { return false }
        guard let first else { return true }
        if first.minor { return true }
        return problemCount(redraw) <= problemCount(first)
    }
}

/// His optional say while a chat photo is on screen for the judge. No choice leaves the judge's decision.
public enum PhotoReviewChoice: Equatable, Sendable {
    /// Hold this picture even if the judge would drop it for a quality reason.
    case keep
    /// Accept whatever the judge decides.
    case letGo
}

/// Combines his choice with the judge. A picture that may show anyone under 18 is thrown away,
/// and Keep is not offered for it, whatever he tapped.
public enum ChatPhotoReview {
    public enum Outcome: Equatable, Sendable {
        /// Keep this picture. Do not draw another.
        case keepThis
        /// The judge's redraw stands (he let it go, or he did not choose).
        case redraw(DirectorRow)
        /// Throw this picture away.
        case discard
    }

    /// False once the answer may show anyone under 18. Keep can sit on screen while the judge is
    /// still looking, because that answer is not in yet. After a minor flag it is withdrawn, and a
    /// Keep tap already made does not save the picture.
    public static func offersKeep(_ verdict: ComicJudge.Verdict?) -> Bool {
        verdict?.minor != true
    }

    /// No choice and Let it go both leave `ChatPhotoJudge.decide` as it is. Keep holds this picture
    /// when the judge would redraw it for another woman or a broken body. A minor flag is always
    /// `.discard`.
    public static func resolve(verdict: ComicJudge.Verdict?, choice: PhotoReviewChoice?, row: DirectorRow, attempt: Int) -> Outcome {
        if verdict?.minor == true { return .discard }
        switch ChatPhotoJudge.decide(verdict, row: row, attempt: attempt) {
        case .discard:
            return .discard
        case .keep:
            return .keepThis
        case .redraw(let promoted):
            if choice == .keep { return .keepThis }
            return .redraw(promoted)
        }
    }

    /// The redraw is the one he sees when he chose Keep and it is not a minor. Otherwise the
    /// existing comparison stands. A redraw that may show a minor is not the one kept.
    public static func preferShownRedraw(first: ComicJudge.Verdict?, redraw: ComicJudge.Verdict?, choice: PhotoReviewChoice?) -> Bool {
        if redraw?.minor == true { return false }
        if choice == .keep { return true }
        return ChatPhotoJudge.preferRedraw(first: first, redraw: redraw)
    }
}
