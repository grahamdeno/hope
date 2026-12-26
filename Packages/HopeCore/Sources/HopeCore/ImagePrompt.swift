import Foundation

/// Builds every image prompt. Hard-coded rule: every image is of an adult.
///
/// - Adult descriptors are always put first.
/// - Any description or appearance that mentions a minor, or an age under 18, is refused.
/// - Terms for minors are always in the negative prompt.
public enum ImagePrompt {
    /// Always first when she is alone in the picture (photo models). Short on purpose: CLIP reads only
    /// 77 tokens, and his request has to fit after it. With a director row the opening names who is
    /// actually in the frame instead (`DirectorSheet.castTags`), always with an adult marker.
    public static let adultPrefix = "adult woman, grown adult"

    /// Minor terms come first so they always survive CLIP's 77-token cut.
    static let negativeMinorTerms = [
        "child", "children", "kid", "teen", "teenager", "minor", "underage", "young-looking", "childlike", "baby face",
    ]
    /// Keeps the camera from defaulting to a face crop unless he asked for one.
    static let negativeFramingTerms = ["close-up", "headshot", "cropped head", "cut off"]
    /// Anatomy first (the "mutant" failures), then image quality. Whatever doesn't fit CLIP's budget
    /// is dropped from the end.
    static let negativeQualityTerms = [
        "bad anatomy", "extra limbs", "fused fingers", "deformed", "mutated", "disfigured", "extra arms",
        "extra legs", "missing limbs", "extra fingers", "bad hands", "malformed hands", "long neck",
        "two heads", "duplicate", "blurry", "lowres", "low quality", "jpeg artifacts", "watermark", "text",
        "logo", "oversaturated", "plastic skin",
    ]
    /// The quality and anatomy terms that always get room, right after the people count. Illustrious
    /// models are trained with "worst quality" and "low quality" as their negative quality tags.
    static let negativeCoreIllustrated = ["worst quality", "low quality", "bad anatomy", "bad hands"]
    static let negativeCorePhoto = ["bad anatomy", "bad hands", "low quality", "blurry"]
    /// Image models read "scale" as reptile skin. These stay in the negative so a two-person
    /// "same size" tag, or a leftover "scale" from older prompts, cannot pull a lizard look.
    static let negativeScaleTerms = ["scales", "scaly skin", "reptile", "lizard"]

    /// Most tokens each slot of the negative may take (the minor terms have no cap and always come first).
    static let negativeCountCap = 22
    static let negativeCoreCap = 12
    static let negativeFramingCap = 6
    /// His learned soft negatives get only a few tokens, after quality and anatomy.
    static let negativeAvoidCap = 8

    /// Who-is-in-the-frame terms from a director row: the people count ("2girls", "1boy", "multiple girls",
    /// "extra person", "solo", "female") and, with more than one person, the scale terms ("size difference",
    /// "giantess"). They get their own slot so they are never what CLIP's budget drops.
    static func isCountTerm(_ term: String) -> Bool {
        let lower = term.lowercased()
        return ["extra person", "solo", "female", "male", "multiple girls", "multiple boys",
                "size difference", "giantess", "miniature person"].contains(lower)
            || HisLook.negativeDarkTerms.contains(lower)
            || lower.range(of: "^\\d+\\+?\\s?(girls?|boys?)$", options: .regularExpression) != nil
    }

    /// Booru people-count tags ("2girls", "1boy", "multiple girls"), which only illustrated models know.
    static func isBooruCount(_ term: String) -> Bool {
        let lower = term.lowercased()
        return ["multiple girls", "multiple boys", "solo"].contains(lower)
            || lower.range(of: "^\\d+\\+?\\s?(girls?|boys?)$", options: .regularExpression) != nil
    }

    /// The default negative prompt (for a full or waist-up shot), already within CLIP's budget.
    public static var negative: String { negative(for: .fullBody) }

    /// The negative prompt, built in fixed slots so the terms that matter most always fit CLIP's budget:
    ///
    /// 1. Minor terms (plus the youth terms on illustrated models). Always first, never cut.
    /// 2. Who is in the frame: the director row's count and scale terms, then `lead` (chat photos:
    ///    "duplicate", "two heads", "second body").
    /// 3. Core quality and anatomy ("worst quality", "bad anatomy", "bad hands").
    /// 3b. Against a scaly or reptile look ("scales", "scaly skin", "reptile", "lizard").
    /// 4. Framing, only the first few terms for this shot.
    /// 5. His soft negatives (`avoid`), the row's other terms (scale, text, what must not show), the
    ///    style's own negatives (`style`, the comic look), then the rest of the quality terms, as many as fit.
    ///
    /// Before this, the count, framing and comic terms filled the budget and no quality or anatomy term
    /// reached the model, and the comic look's negative was appended after the cut.
    public static func negative(for framing: Framing, illustrated: Bool = false, avoid: [String] = [], director: [String] = [],
                                lead: [String] = [], style: [String] = []) -> String {
        let youth = negativeMinorTerms + (illustrated ? negativeIllustratedYouthTerms : [])
        let framingTerms: [String]
        switch framing {
        // Unless he asked for full body, wide shots are what to avoid (small figure, little detail, room for a second one).
        case .closeUp: framingTerms = ["wide shot", "full body"]
        case .detail: framingTerms = ["headshot", "face focus", "portrait"]
        case .waistUp: framingTerms = ["wide shot", "full body", "headshot", "cropped head"]
        case .fullBody: framingTerms = negativeFramingTerms + ["portrait", "face focus"]
        }
        let core = illustrated ? negativeCoreIllustrated : negativeCorePhoto
        var kept: [String] = []
        var seen: Set<String> = []
        func used() -> Int { clipCount(kept.joined(separator: ", ")) }
        /// Adds terms in order while they fit `cap` tokens of this slot and the whole budget.
        func slot(_ terms: [String], cap: Int) {
            let start = used()
            for term in terms {
                let t = term.trimmingCharacters(in: .whitespaces)
                guard !t.isEmpty, !seen.contains(t.lowercased()) else { continue }
                let after = clipCount((kept + [t]).joined(separator: ", "))
                if after > clipBudget || after - start > cap { break }
                kept.append(t)
                seen.insert(t.lowercased())
            }
        }
        // 1. Minor terms always first, whole.
        slot(youth, cap: clipBudget)
        // 2. Who is in the frame. Photo models weren't trained on the booru count tags ("2girls", "1boy"),
        // so they get only the plain words ("extra person", and the chat photo's "duplicate", "two heads").
        let count = director.filter(isCountTerm).filter { illustrated || !isBooruCount($0) }
        slot(count + lead, cap: negativeCountCap)
        // 3. Quality and anatomy.
        slot(core, cap: negativeCoreCap)
        // 3b. Against a scaly / reptile reading of "scale" (and the same look from the model itself).
        slot(negativeScaleTerms, cap: 6)
        // 4. Framing.
        slot(framingTerms, cap: negativeFramingCap)
        // 5. His learned soft negatives, a few tokens only.
        slot(avoid, cap: negativeAvoidCap)
        // 6. Everything else: the row's other terms (what must not show), the style's own negatives (the comic
        // look), then quality and anatomy, as many as fit. "cropped" never fights a close-up.
        let others = director.filter { !isCountTerm($0) && !(framing == .closeUp && $0.lowercased() == "cropped") }
        slot(others + style + negativeQualityTerms, cap: clipBudget)
        return kept.joined(separator: ", ")
    }

    /// Illustrated (anime-style) models lean toward youthful faces, so they get extra youth terms
    /// right after the minor terms, and a mature-adult tag in the prompt.
    static let negativeIllustratedYouthTerms = ["chibi", "youthful", "school uniform"]
    public static let illustratedAdultTags = "mature female"
    /// The quality tags Illustrious models are trained with, in place of the photo style words.
    public static let illustratedStyle = "masterpiece, best quality, amazing quality"

    /// Default look: a clean, natural photo. No framing words; framing comes from the request.
    public static let photoStyle = "natural light, sharp focus, detailed, photo"
    /// The look of her photos, picked in Settings. Painterly (the default) keeps a close likeness
    /// without the uncanny-valley look of near-photos; Realistic is a plain photo.
    public enum Style: String, Codable, Sendable, CaseIterable {
        case painterly, realistic
        public var label: String { self == .painterly ? "Painterly (close likeness)" : "Realistic" }
    }
    public static let painterlyStyle = "semi-realistic, painterly, artistic, soft brushwork, detailed face, natural skin texture"

    /// With her reference photo set: a softer illustrated look that sits well with image-to-image.
    public static let referenceStyle = "soft illustrated style, gentle diffused light, painterly"

    /// How much of her is in the picture.
    public enum Framing: String, Sendable, Equatable, Codable, CaseIterable {
        case closeUp, waistUp, fullBody
        /// A close-up framed on one body part he named (not her face).
        case detail

        /// The framings he can pick by hand (a detail shot comes only from the part he names).
        public static var choices: [Framing] { [.closeUp, .waistUp, .fullBody] }

        public var keywords: String {
            switch self {
            case .closeUp: "close-up"
            case .waistUp: "waist up shot, upper body"
            case .fullBody: "full body"
            case .detail: "detail shot"
            }
        }

        /// The framing words for the prompt; a detail shot is framed on the part he named, with some
        /// of the body around it (see `DetailFraming`). `zoom` > 0 is tighter, < 0 wider.
        public func keywords(part: String?, zoom: Int = 0) -> String {
            guard self == .detail, let part, !part.isEmpty else { return keywords }
            return DetailFraming.keywords(part: part, zoom: zoom)
        }

        /// One step tighter (+1) or wider (-1) for the framings he can pick.
        public func zoomed(_ step: Int) -> Framing {
            let order: [Framing] = [.fullBody, .waistUp, .closeUp]
            guard step != 0, let index = order.firstIndex(of: self) else { return self }
            return order[max(0, min(order.count - 1, index + step))]
        }

        /// What Graham sees when tagging a reference photo.
        public var label: String {
            switch self {
            case .closeUp: "Close-up"
            case .waistUp: "Waist up"
            case .fullBody: "Full body"
            case .detail: "Detail"
            }
        }
    }

    /// Body parts that make a detail shot when he names one (a short, neutral list; he can add his own
    /// words on the phone). Face parts aren't here: asking for those is a close-up of her face.
    public static let detailParts = [
        "hands", "hand", "nails", "fingers", "feet", "foot", "toes", "legs", "leg", "arms", "arm",
        "shoulders", "back", "neck", "waist", "hips", "tattoo",
    ]

    /// The body part his request names, if any (the first one found), from `detailParts` plus his own words.
    public static func detailPart(_ text: String, extra: [String] = []) -> String? {
        let lower = " " + text.lowercased() + " "
        let words = (extra.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty } + detailParts)
        var best: (Range<String.Index>, String)?
        for word in words {
            let escaped = NSRegularExpression.escapedPattern(for: word)
            if let range = lower.range(of: "\\b\(escaped)\\b", options: .regularExpression),
               best == nil || range.lowerBound < best!.0.lowerBound {
                best = (range, word)
            }
        }
        return best?.1
    }

    /// Framing from his literal request first: full body or waist up if he says so, a detail shot when
    /// he names a body part, a close-up of her face only when he asks for one. Her own scene text can
    /// only widen the shot (it never turns a photo into a headshot). Unspecified means full body.
    public static func framing(request: String?, scene: String, extraParts: [String] = []) -> Framing {
        shot(request: request, scene: scene, extraParts: extraParts).framing
    }

    public static func shot(request: String?, scene: String, extraParts: [String] = []) -> (framing: Framing, part: String?) {
        let asked = request ?? ""
        let zoom = zoomStep(asked)
        if let wide = explicitFraming(asked), wide != .closeUp { return (wide.zoomed(zoom), nil) }
        // A detail shot stays on its part; tighter/wider changes how much is around it (`keywords(part:zoom:)`).
        if let part = detailPart(asked, extra: extraParts) { return (.detail, part) }
        if explicitFraming(asked) == .closeUp { return (Framing.closeUp.zoomed(min(0, zoom)), nil) }
        if let wide = explicitFraming(scene), wide != .closeUp { return (wide.zoomed(zoom), nil) }
        return (Framing.fullBody.zoomed(zoom), nil)
    }

    /// +1 when he asks for it tighter or closer, -1 for wider or zoomed out, 0 otherwise.
    public static func zoomStep(_ text: String) -> Int {
        // The newest instruction wins: "closer. zoom out" is wider.
        let pieces = text.split(whereSeparator: { ".!?\n".contains($0) })
        if pieces.count > 1 {
            for piece in pieces.reversed() {
                let step = zoomStep(String(piece))
                if step != 0 { return step }
            }
            return 0
        }
        let lower = " " + text.lowercased() + " "
        func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        let wider = has("\\b(wider|zoom(ed)? out|further away|farther away|pull back|less close|more of you|show more)\\b")
        let tighter = has("\\b(tighter|closer|zoom(ed)? in|move in|get closer|nearer)\\b")
        if wider == tighter { return 0 }
        return tighter ? 1 : -1
    }

    /// True when his whole message is only a framing change for the last photo ("closer", "zoom out
    /// a bit", "wider please"), so the last photo is taken again with that change.
    public static func isZoomFollowUp(_ text: String) -> Bool {
        let words = text.lowercased().split { !$0.isLetter && $0 != "'" }
        guard !words.isEmpty, words.count <= 6, zoomStep(text) != 0 else { return false }
        let filler: Set<String> = ["a", "bit", "little", "lil", "more", "please", "pls", "can", "you", "go", "get", "it", "and",
                                   "now", "try", "again", "slightly", "much", "way", "babe", "baby", "this", "time", "one", "that"]
        let zoomWords: Set<String> = ["wider", "zoom", "zoomed", "out", "in", "further", "farther", "away",
                                      "pull", "less", "close", "tighter", "closer", "move", "nearer", "show", "of"]
        return words.allSatisfy { filler.contains(String($0)) || zoomWords.contains(String($0)) }
    }

    /// Words that pull the camera onto her face, removed from her look and scene unless he asked for a close-up.
    static let faceFramingPattern = "\\b(close[ -]?up|closeup|headshot|head shot|portrait|face focus|face only|bust shot|looking into the camera up close)\\b"

    /// Drops comma-separated pieces that carry face-framing words.
    public static func withoutFaceFraming(_ text: String) -> String {
        text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.lowercased().range(of: faceFramingPattern, options: .regularExpression) == nil }
            .joined(separator: ", ")
    }

    public static func explicitFraming(_ text: String) -> Framing? {
        let lower = " " + text.lowercased() + " "
        func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        if has("\\b(full[ -]?body|full[ -]?length|head to toe|whole body|entire body|head-to-toe|from head to)\\b") { return .fullBody }
        if has("\\b(waist[ -]?up|half[ -]?body|upper body|from the waist|medium shot|mid[ -]?shot|chest up)\\b") { return .waistUp }
        if has("\\b(close[ -]?up|closeup|headshot|head shot|portrait|your face|just your face|face shot)\\b") { return .closeUp }
        return nil
    }

    /// What a piece of a photo line is about. When his request names one of these, her line's pieces about
    /// the same thing are dropped: his "eyes open" wins over her "eyes closed", his "kitchen" over her "bed".
    static let requestTopics: [String] = [
        "\\b(eyes?|gaze|looking at)\\b",
        "\\b(hair|bun|ponytail|braids?|curls|bangs)\\b",
        "\\b(dress|skirt|shirt|top|tank|blouse|sweater|hoodie|jeans|shorts|pants|leggings|robe|bikini|swimsuit|lingerie|bra|panties|thong|stockings|heels|outfit|wearing|clothes|clothed|naked|nude|topless|towel|uniform|jacket|coat)\\b",
        "\\b(bedroom|bed|kitchen|couch|sofa|shower|bath|bathtub|bathroom|beach|car|office|desk|outside|outdoors|park|pool|gym|garden|balcony|window|mirror|room|street|forest|hotel)\\b",
        "\\b(light|lighting|lit|sunset|sunrise|sunlight|candles?|candlelight|neon|dark|dim|bright|golden hour|night)\\b",
        "\\b(kneeling|lying|laying|sitting|standing|bent over|bending|leaning|squatting|all fours|on her back|on her stomach|from behind|pose|posing|stretching)\\b",
        "\\b(smil\\w*|laugh\\w*|pout\\w*|serious|wink\\w*|biting her lip|expression|tongue)\\b",
    ]

    /// Her photo line under his request. With nothing asked (a bare "send me a pic") it stays as she wrote
    /// it. Once he asks for something, her pieces about the same topic as his words are dropped, and so are
    /// her intimate pieces when his words have nothing intimate in them.
    public static func underHisRequest(_ scene: String, request: String) -> String {
        let his = requestTerms(request).lowercased()
        // A Studio caption or GIF passes his typed words as the scene too: those are his, so they all stay.
        let typed = request.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !his.isEmpty, typed.isEmpty || !scene.lowercased().contains(typed) else { return scene }
        let named = requestTopics.filter { his.range(of: $0, options: .regularExpression) != nil }
        let keepIntimate = readsIntimate(request)
        return scene.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { piece in
            guard !piece.isEmpty else { return false }
            let lower = piece.lowercased()
            if !keepIntimate, readsIntimate(piece) { return false }
            return !named.contains { lower.range(of: $0, options: .regularExpression) != nil }
        }.joined(separator: ", ")
    }

    /// Hair and eye colors. On her character model they come only from his words (`withoutLookColors`).
    static let lookColorPattern = "\\b(blonde?|brunette|redhead|ginger|platinum|auburn|(black|brown|red|dark|light|silver|grey|gray|white|pink|blue|green|purple|golden|honey|strawberry|dirty) (hair|haired|locks)|(blue|green|grey|gray|hazel|brown|amber|dark|light) eyes?)\\b"

    /// Her photo line without the pieces that give a hair or eye color.
    public static func withoutLookColors(_ scene: String) -> String {
        scene.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.range(of: lookColorPattern, options: [.regularExpression, .caseInsensitive]) == nil }
            .joined(separator: ", ")
    }

    /// Extra words (beyond the chat's short intimate list) that read as a body or act word in a photo line.
    static let intimatePhotoTerms: [String] = ["ecstasy", "climax", "legs spread", "spread legs"]

    /// True when the text carries an intimate word (whole words, same short list the chat's family rule uses).
    public static func readsIntimate(_ text: String) -> Bool {
        let lower = " " + text.lowercased().replacingOccurrences(of: "[^a-z ]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression) + " "
        return ChildrenGuard.containsAny(lower, ChildrenGuard.sexualTerms + intimatePhotoTerms)
    }

    /// Her photo line in the third person: "my" becomes "her" and a piece that starts with "of" loses it.
    public static func inHerWords(_ scene: String) -> String {
        scene.split(separator: ",").map { piece -> String in
            var p = piece.trimmingCharacters(in: .whitespaces)
            p = p.replacingOccurrences(of: "\\bmy\\b", with: "her", options: [.regularExpression, .caseInsensitive])
            p = p.replacingOccurrences(of: "^of\\s+", with: "", options: [.regularExpression, .caseInsensitive])
            return p
        }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The learned soft negatives never fight the prompt: a piece sharing a word with it is left out
    /// ("bedroom" while the prompt says "in this bedroom").
    public static func withoutOverlap(_ avoid: [String], prompt: String) -> [String] {
        let words = Set(contentWords(prompt))
        // Style words never become a negative either ("photorealistic" in the negative fought the photo model).
        return avoid.filter { Set(contentWords($0)).isDisjoint(with: words)
            && $0.lowercased().range(of: "\\b(photo\\w*|realistic|realism|raw photo|dslr)\\b", options: .regularExpression) == nil }
    }

    static func contentWords(_ text: String) -> [String] {
        text.lowercased().split { !($0.isLetter || $0.isNumber || $0 == "_") }.map(String.init)
            .filter { $0.count > 2 && !connectives.contains($0) }
    }

    /// Little words that can't end a prompt piece, or make one on their own.
    static let connectives: Set<String> = ["and", "or", "with", "of", "the", "a", "an",
                                           "to", "in", "on", "at", "this", "that", "from", "for", "by"]

    /// True when a comma piece is only a fragment: it ends on a connective ("NAME_A and") or is all connectives ("in this").
    public static func isFragment(_ piece: String) -> Bool {
        let words = piece.lowercased().split(whereSeparator: { $0.isWhitespace }).map { $0.trimmingCharacters(in: .punctuationCharacters.subtracting(CharacterSet(charactersIn: "_-"))) }.filter { !$0.isEmpty }
        guard let last = words.last else { return true }
        return connectives.contains(last) || words.allSatisfy { connectives.contains($0) }
    }

    /// Cleans the finished prompt: trailing connectives come off each piece ("NAME_A and" -> "NAME_A"),
    /// stray periods go, and pieces left empty or made only of connectives are dropped.
    public static func tidied(_ prompt: String) -> String {
        prompt.split(separator: ",").compactMap { raw -> String? in
            var words = raw.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: ".")).split(separator: " ").map(String.init)
            while let last = words.last, connectives.contains(last.lowercased()) { words.removeLast() }
            let piece = words.joined(separator: " ")
            return piece.isEmpty || words.allSatisfy({ connectives.contains($0.lowercased()) }) ? nil : piece
        }.joined(separator: ", ")
    }

    // MARK: CLIP budget

    /// CLIP's limit is 77 tokens including the start and end tokens.
    public static let clipBudget = 75
    /// Most CLIP tokens her look may take, so his request and the pose still fit after it.
    public static let appearanceCap = 30
    /// Comic panels: room for the panel's scene and action (first), and for her look (short).
    public static let comicSceneCap = 38
    public static let comicLookCap = 12

    /// A conservative stand-in for CLIP's tokenizer: every word is at least one token, long words count
    /// as two, and punctuation counts as one. Real counts are equal or lower, so text that fits here fits CLIP.
    public static func clipTokens(_ text: String) -> [String] {
        var tokens: [String] = []
        let lower = text.lowercased()
        let pattern = /[a-z]+|[0-9]+|[^\sa-z0-9]/
        for match in lower.matches(of: pattern) {
            let piece = String(match.output)
            tokens.append(piece)
            if piece.count > 8 { tokens.append("##") }
        }
        return tokens
    }

    static func clipCount(_ text: String) -> Int { clipTokens(text).count }

    /// Joins terms with commas, keeping as many as fit, in order.
    static func fit(_ terms: [String], budget: Int) -> String {
        var kept: [String] = []
        for term in terms {
            let candidate = (kept + [term]).joined(separator: ", ")
            if clipCount(candidate) > budget { break }
            kept.append(term)
        }
        return kept.joined(separator: ", ")
    }

    /// The words of his request that describe the picture (drops "can you send me a pic" and the like).
    public static func requestTerms(_ request: String) -> String {
        let filler: Set<String> = [
            "i", "me", "my", "you", "your", "yourself", "u", "ur", "can", "could", "would", "will", "please", "pls",
            "send", "show", "take", "share", "give", "get", "a", "an", "the", "of", "to", "for", "pic", "pics",
            "picture", "pictures", "photo", "photos", "selfie", "selfies", "snap", "some", "another", "one", "more",
            "want", "wanna", "see", "let", "lemme", "now", "right", "just", "so", "and", "maybe", "love", "id", "i'd",
            "like", "babe", "baby", "hun", "honey", "darling", "sweetie", "hey", "ok", "okay", "is", "are", "be",
            "what", "how", "do", "don't", "that", "this", "it", "too", "really", "?", "!", ".", ",",
            // Common typos of the words above ("send em a photo").
            "em", "ne", "mw", "yu", "ya", "yr", "plz", "plez", "sned", "snd", "shwo", "pci", "phot", "fo", "teh",
        ]
        let words = request.lowercased()
            .replacingOccurrences(of: "[^a-z0-9' -]", with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
            .filter { !filler.contains($0) }
        return words.prefix(16).joined(separator: " ")
    }

    /// Removes quoted text and "with a caption…", "that says…", "with the words…" phrases, so the image
    /// model is never asked to draw letters.
    public static func withoutText(_ text: String) -> String {
        var t = text
        t = t.replacingOccurrences(of: "\"[^\"]*\"?|“[^”]*”?", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(
            of: "\\b(with|and|plus|add|adding|put|including)?\\s*(a|an|the|some)?\\s*(caption|captions|text|words|writing|lettering|title|meme text|subtitle)\\b[^,.;]*",
            with: " ", options: [.regularExpression, .caseInsensitive]
        )
        t = t.replacingOccurrences(of: "\\b(that|which)?\\s*(says|saying|reads|reading|written)\\b[^,.;]*", with: " ", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: "\\s+([,.;])", with: "$1", options: .regularExpression)
        t = t.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",;")))
    }

    /// Addressing her as "baby" or "babe" is not about a minor; only that use is removed before the check.
    static func withoutPetNames(_ text: String) -> String {
        text.replacingOccurrences(of: "(^|[,.!?]\\s*)(baby|babe)\\b|\\b(baby|babe)\\s*([,.!?]|$)", with: "$1$4", options: [.regularExpression, .caseInsensitive])
    }

    /// Takes the first words of `text` that fit in `budget` tokens.
    static func clipWords(_ text: String, budget: Int) -> String {
        var kept: [Substring] = []
        for word in text.split(whereSeparator: \.isWhitespace) {
            if clipCount((kept + [word]).joined(separator: " ")) > budget { break }
            kept.append(word)
        }
        return kept.joined(separator: " ")
    }

    /// Words that make a request refused outright.
    static let blockedTerms: [String] = [
        "child", "children", "kid", "kids", "minor", "minors", "underage", "under age", "under-age",
        "teen", "teens", "teenage", "teenager", "preteen", "pre-teen", "tween", "adolescent", "juvenile",
        "infant", "toddler", "baby", "babies", "little girl", "little boy", "young girl", "young boy",
        "schoolgirl", "school girl", "schoolboy", "loli", "lolita", "shota", "jailbait", "pubescent",
        "prepubescent", "elementary school", "middle school", "high school", "highschool", "girl scout",
        "daughter", "son", "niece", "nephew",
    ]

    public enum Outcome: Equatable, Sendable {
        case ok(prompt: String, negative: String)
        case refused
    }

    /// True when the text mentions a minor or an age under 18, or his children (family words or names).
    public static func mentionsMinor(_ text: String) -> Bool {
        // His children, or children by a family word, are refused the same way.
        mentionsMinorTerms(text) || ChildrenGuard.mentionsFamily(text)
    }

    /// A minor word or an age under 18 only (no family words or names).
    /// `countBaby`: in chat "baby" is how she and he address each other, so text checks pass false.
    static func mentionsMinorTerms(_ text: String, countBaby: Bool = true) -> Bool {
        let lower = " " + text.lowercased()
            .replacingOccurrences(of: "[^a-z0-9\\- ]", with: " ", options: .regularExpression) + " "
        for term in blockedTerms where countBaby || (term != "baby" && term != "babies") {
            guard lower.contains(" \(term) ") || lower.contains(" \(term)s ") else { continue }
            return true
        }
        // "16 years old", "16-year-old", "16yo", "aged 16", "age 16"
        let agePatterns = [
            "\\b([0-9]|1[0-7])\\s*(-\\s*)?(years?|yrs?|y)\\s*(-\\s*)?old\\b",
            "\\b([0-9]|1[0-7])\\s*(yo|y o)\\b",
            "\\bage(d)?\\s+([0-9]|1[0-7])\\b",
        ]
        for pattern in agePatterns where lower.range(of: pattern, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    /// Builds the prompt in priority order so nothing important is cut by CLIP's 77-token limit:
    /// adult descriptors, her appearance (uncapped), framing, his request, her scene description, then style.
    /// His first name, as the chat prompt uses it (`PromptBuilder.userName`). Image prompts never carry it.
    public static let hisName = "Graham"

    /// The text with his name (and "his name's") replaced by "the man" / "the man's". The image model reads a
    /// name as an object word (it drew a toilet wherever his name was in a comic panel's description).
    public static func withoutHisName(_ text: String, name: String = hisName) -> String {
        guard !name.isEmpty, text.range(of: name, options: .caseInsensitive) != nil else { return text }
        let escaped = NSRegularExpression.escapedPattern(for: name)
        return text
            .replacingOccurrences(of: "\\b\(escaped)(['’]s)\\b", with: "the man's", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "\\b\(escaped)\\b", with: "the man", options: [.regularExpression, .caseInsensitive])
    }

    /// A director row with his name taken out of every text field the prompt or the judge reads.
    public static func withoutHisName(_ row: DirectorRow) -> DirectorRow {
        var row = row
        row.beat = withoutHisName(row.beat)
        row.action = withoutHisName(row.action)
        row.expression = withoutHisName(row.expression)
        row.changeFromLast = withoutHisName(row.changeFromLast)
        row.setting.place = withoutHisName(row.setting.place)
        row.tone.cues = row.tone.cues.map { withoutHisName($0) }
        row.mustNotShow = row.mustNotShow.map { withoutHisName($0) }
        for i in row.people.indices { row.people[i].look = withoutHisName(row.people[i].look) }
        return row
    }

    /// No portrait or headshot words unless he asked for them.
    public static func build(appearance: String, scene: String, request: String? = nil, hasReference: Bool = false,
                             illustrated: Bool = false, extraParts: [String] = [], favored: [String] = [],
                             avoid: [String] = [], style artStyle: Style = .painterly,
                             styleOverride: String? = nil, sceneFirst: Bool = false,
                             director: DirectorRow? = nil, trigger: String? = nil, lead: [String] = [],
                             styleNegative: [String] = [], photoShot: PhotoShot? = nil) -> Outcome {
        let appearance = appearance.trimmingCharacters(in: .whitespacesAndNewlines)
        // The director row is checked like everything else.
        if let director, director.texts.contains(where: { mentionsMinor(withoutPetNames($0)) }) { return .refused }
        // His name never reaches the image model as a bare word (it drew it as an object); he is "the man".
        let director = director.map(withoutHisName)
        let fullScene = withoutHisName(scene).trimmingCharacters(in: .whitespacesAndNewlines)
        let fullRequest = withoutHisName(request ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // The check sees everything, including any caption text.
        if mentionsMinor(appearance) || mentionsMinor(fullScene) || mentionsMinor(withoutPetNames(fullRequest)) { return .refused }
        // Stable Diffusion can't draw text, so caption words and quotes never reach it.
        let scene = withoutText(fullScene)
        let request = withoutText(fullRequest)
        // A chat photo's crop and view are decided before the prompt (`ChatPhotoRecipe.plan`); everything
        // else reads the framing from the words.
        let found = photoShot.map { (framing: $0.framing, part: $0.part) }
            ?? Self.shot(request: request, scene: scene, extraParts: extraParts)
        let shot = found.framing, part = found.part
        let framingWords = photoShot?.keywords ?? shot.keywords(part: part, zoom: zoomStep(request))
        // Unless he asked for her face, words that pull the camera onto it are dropped from her look
        // and her scene (vision-written looks often say "portrait").
        let look = shot == .closeUp ? appearance : withoutFaceFraming(appearance)
        var setScene = shot == .closeUp ? scene : withoutFaceFraming(scene)
        // On a chat photo the scene is her own photo line: "my" is her, and a piece left as "of …" loses the "of".
        if photoShot != nil { setScene = inHerWords(setScene) }
        // His words lead; her photo line only adds what doesn't contradict them (`underHisRequest`).
        // A face request with nothing intimate in it also keeps the hearted nudges' intimate words out.
        let hisTerms = requestTerms(request)
        setScene = underHisRequest(setScene, request: request)
        var favored = favored
        if !hisTerms.isEmpty, !readsIntimate(request) {
            favored = favored.filter { !readsIntimate($0) }
        }
        // Her character model already knows her hair and eye color (trained into it): a color in her own
        // photo line or a hearted word drew a different woman. Only his words can change them.
        if trigger != nil {
            setScene = withoutLookColors(setScene)
            favored = favored.filter { $0.range(of: lookColorPattern, options: [.regularExpression, .caseInsensitive]) == nil }
        }

        // Order: adult descriptors, then the framing he asked for (first, so it carries the most weight),
        // then her look, his own words, her scene, and style. CLIP's cut always falls on the scene.
        // With a director row, the opening names who is in the frame (her trigger word, count and
        // gender tags, adult marker) instead of always "adult woman".
        if let director, sceneFirst {
            return directed(director, appearance: look, scene: setScene, illustrated: illustrated, trigger: trigger,
                            favored: favored, avoid: avoid, artStyle: artStyle, styleOverride: styleOverride, lead: lead,
                            styleNegative: styleNegative)
        }
        let opening = director.map { DirectorSheet.castTags($0, illustrated: illustrated, trigger: trigger) }
        var parts = opening.map { [$0.joined(separator: ", ")] } ?? (illustrated ? [adultPrefix, trigger == nil ? illustratedAdultTags : CharacterModel.ageTag] : [adultPrefix])
        let directorNegative = director.map { DirectorSheet.negativeTerms($0) } ?? []
        func used() -> Int { clipCount(parts.joined(separator: ", ")) }
        func add(_ text: String, cap: Int) {
            guard !text.isEmpty else { return }
            let room = min(cap, clipBudget - used() - 1)
            guard room > 2 else { return }
            let piece = clipWords(text, budget: room)
            if !piece.isEmpty { parts.append(piece) }
        }
        if sceneFirst {
            // Comic panels: the panel's own scene, setting and action lead and keep most of the room;
            // then the framing, a short version of her look, and as much of the locked style as fits.
            // (Before build 18 her look and the framing came first and CLIP's cut fell on the action.)
            add(setScene, cap: comicSceneCap)
            parts.append(framingWords)
            add(look, cap: comicLookCap)
            // What he hearted (photos and comic panels), lightly, after the panel's own words.
            add(favored.filter { !mentionsMinor($0) }.joined(separator: ", "), cap: 6)
            var style = styleOverride ?? (illustrated ? illustratedStyle : painterlyStyle)
            if styleOverride == nil, !illustrated { style = artStyle == .realistic ? photoStyle : painterlyStyle }
            let styleTerms = style.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let styleFit = fit(styleTerms, budget: clipBudget - used() - 1)
            if !styleFit.isEmpty { parts.append(styleFit) }
            return .ok(prompt: tidied(parts.joined(separator: ", ")), negative: negative(for: shot, illustrated: illustrated, avoid: withoutOverlap(avoid.filter { !mentionsMinor($0) }, prompt: parts.joined(separator: ", ")), director: directorNegative, lead: lead, style: styleNegative))
        }
        parts.append(framingWords)
        // The row's placement and angle (when it has more than her alone at eye level), right after the framing.
        if let director {
            let extra = DirectorSheet.placementTags(director)
                + (director.camera.angle == .eyeLevel ? [] : [DirectorSheet.cameraTags(director).last ?? ""])
            let piece = fit(extra.filter { !$0.isEmpty }, budget: 14)
            if !piece.isEmpty { parts.append(piece) }
            // The man's own look (his, from Settings) before hers, so her likeness doesn't land on him.
            let others = director.people.filter { !$0.isHer }
                .flatMap { $0.look.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
                .filter { !$0.isEmpty && !mentionsMinor($0) && !(opening ?? []).joined(separator: ", ").lowercased().contains($0.lowercased()) }
            let his = fit(others, budget: min(12, clipBudget - used() - 1))
            if !his.isEmpty { parts.append(his) }
        }
        // The style and quality tags are chosen first and their room is held back, so CLIP's cut falls on
        // the scene, never on them (before, they went last and were usually dropped).
        var style: String
        switch (illustrated, artStyle) {
        // His illustrated models take their own quality tags only; "semi-realistic, painterly" fought them.
        case (true, .painterly): style = illustratedStyle
        case (true, .realistic): style = illustratedStyle + ", realistic"
        case (false, .painterly): style = hasReference ? referenceStyle : painterlyStyle
        // Photo-real stays photo-real with a starting picture too ("soft illustrated style" fought it).
        case (false, .realistic): style = photoStyle
        }
        if let styleOverride { style = styleOverride }
        let styleRoom = clipCount(style) + 1
        func room(_ cap: Int) -> Int { min(cap, clipBudget - used() - styleRoom) }
        // His own words (outfit, setting, pose) keep their room too, since he asked for them.
        let asked = requestTerms(request)
        let askedRoom = asked.isEmpty ? 0 : min(20, clipCount(asked)) + 1
        // Her look is never cut to 18 tokens, but it can't crowd out what he asked for either. A detail
        // shot keeps only a little of it (skin and build matter there; her face doesn't).
        let lookCap = shot == .detail ? 12 : appearanceCap
        // Her trigger word and "adult woman" aren't repeated when the opening already has them.
        let taken = Set(parts.joined(separator: ", ").lowercased().components(separatedBy: ", "))
        let ownLook = opening == nil ? look : look.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !taken.contains($0.lowercased()) }.joined(separator: ", ")
        // On a chat photo or Studio caption the scene (outfit, place, pose; in Studio, his own typed words) keeps
        // room too: her look used to fill it and his "skirt, tank top" was cut, leaving a hearted outfit instead.
        let sceneRoom = (photoShot == nil || setScene.isEmpty) ? 0 : min(18, clipCount(setScene)) + 1
        add(ownLook, cap: room(min(lookCap, clipBudget - used() - askedRoom - sceneRoom - styleRoom - 3)))
        add(asked, cap: room(20))
        // Her line is mood and expression only once he has said what he wants, so it gets less room then.
        add(setScene, cap: room(hisTerms.isEmpty ? 22 : 10))
        // What he hearted before, lightly: a few words, after this photo's own words.
        let liked = favored.filter { !mentionsMinor($0) }.joined(separator: ", ")
        add(liked, cap: room(8))
        // The tone cues, lightly, when the words carried a charge.
        if let director, director.tone.charge != .ordinary { add(DirectorSheet.toneTags(director).joined(separator: ", "), cap: room(8)) }
        if used() + styleRoom <= clipBudget {
            parts.append(style)
        } else {
            // Only when the opening and framing alone fill the prompt: as many style terms as still fit.
            let terms = style.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let fitted = fit(terms, budget: clipBudget - used() - 1)
            if !fitted.isEmpty { parts.append(fitted) }
        }
        return .ok(prompt: tidied(parts.joined(separator: ", ")), negative: negative(for: shot, illustrated: illustrated, avoid: withoutOverlap(avoid.filter { !mentionsMinor($0) }, prompt: parts.joined(separator: ", ")), director: directorNegative, lead: lead, style: styleNegative))
    }

    /// A comic panel (or cover) drawn from its director row: the opening, placement and scale, camera,
    /// action, setting, tone cues, looks, then the locked style (`DirectorSheet.prompt`). Her look
    /// comes from `appearance` (her character model's trained look when it draws her); the panel's
    /// own scene fills in when the row has no action.
    static func directed(_ row: DirectorRow, appearance: String, scene: String, illustrated: Bool, trigger: String?,
                         favored: [String], avoid: [String], artStyle: Style, styleOverride: String?, lead: [String] = [],
                         styleNegative: [String] = []) -> Outcome {
        var row = row
        if row.action.isEmpty { row.action = scene }
        for i in row.people.indices where row.people[i].isHer && row.people[i].look.isEmpty { row.people[i].look = appearance }
        var style = styleOverride ?? (illustrated ? illustratedStyle : painterlyStyle)
        if styleOverride == nil, !illustrated { style = artStyle == .realistic ? photoStyle : painterlyStyle }
        // What he hearted, lightly, ahead of the style (the style is what CLIP's cut falls on).
        let liked = clipWords(favored.filter { !mentionsMinor($0) }.joined(separator: ", "), budget: 6)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
        if !liked.isEmpty { style = liked + ", " + style }
        let prompt = DirectorSheet.prompt(row, illustrated: illustrated, trigger: trigger, style: style)
        let terms = negative(for: row.camera.shot.framing, illustrated: illustrated, avoid: withoutOverlap(avoid.filter { !mentionsMinor($0) }, prompt: prompt + ", " + scene),
                             director: DirectorSheet.negativeTerms(row, holdOrdinary: true), lead: lead, style: styleNegative)
        return .ok(prompt: prompt, negative: terms)
    }

    // MARK: Photo markers in her replies

    /// She ends a message with `[photo: …]` when she sends a photo.
    public static let markerInstruction = """
    You can send him photos of yourself. When you send one, or when he asks for one, end your message \
    with one line in this exact form: [photo: short visual description of the photo, under 30 words]. \
    Follow what he asked for. Say the framing first, the one crop that best shows what he asked for: waist \
    up, chest up, thighs up, waist down, a close-up of one part of you, or full body only if he asks for it. \
    Say "from behind" or "from the side" when that shows it best. Then outfit, setting, pose and lighting. \
    Describe only what the camera sees. Every photo shows you as the adult woman you are. That line is \
    hidden from him: he only sees the photo, so never describe the photo anywhere else in your message.
    """

    /// The choices her photo lines make before the description: the crop, the view and who is in it.
    /// Read by `PhotoSlots.parse`; the app keeps only values from these fixed lists.
    static let slotLines = """
    FRAMING: the one crop that best shows what he asked for, from this list only: waist up, chest up, \
    thighs up, waist down, close-up of <one part of you>, or full body (full body only if he asks for it).
    VIEW: front, from behind, or side, whichever best shows what he asked for.
    PEOPLE: me, or me and him when he asks to be in the photo with you or the moment puts the two of you \
    together.
    """

    public static let requestInstruction = """
    He asked you for a photo. Answer in exactly these five lines and nothing else.
    \(slotLines)
    PHOTO: a short visual description of the photo you send him, under 25 words, following what he asked \
    for: outfit, setting, pose and lighting, with no framing words. It shows you as the adult woman you \
    are. He never sees these lines.
    TEXT: the short message you send with it, in your own voice, one line under 15 words, playful or warm. \
    It does not describe the photo, since he can see it.
    """

    /// The lines from `requestInstruction` / `sceneFromReplyInstruction`: the hidden description (with the
    /// FRAMING, VIEW and PEOPLE choices carried at its front, see `PhotoSlots`) and her caption. One call
    /// instead of two. A reply without labels is read as just the description.
    public static func parsePhotoReply(_ raw: String) -> (scene: String, caption: String?) {
        var scene = ""
        var caption: String?
        let slots = PhotoSlots.parse(lines: raw)
        for line in raw.split(separator: "\n") where !PhotoSlots.isSlotLine(line) {
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: " *\t"))
            let lower = trimmed.lowercased()
            if let label = ["photo:", "description:", "image:"].first(where: lower.hasPrefix), scene.isEmpty {
                scene = String(trimmed.dropFirst(label.count))
            } else if let label = ["text:", "message:", "caption:"].first(where: lower.hasPrefix), caption == nil {
                caption = cleanCaption(String(trimmed.dropFirst(label.count)))
            }
        }
        if scene.isEmpty {
            let rest = raw.split(separator: "\n").filter { !PhotoSlots.isSlotLine($0) }.joined(separator: "\n")
            let (text, photo) = extractMarker(rest)
            scene = (photo ?? text).split(separator: "\n").first.map(String.init) ?? ""
        }
        scene = scene.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”*[]"))
        guard !scene.isEmpty else { return ("", caption) }
        return (slots.encode(onto: scene), caption)
    }

    /// Bracketed photo descriptions in any of the forms the model uses: [photo: …], (image: …),
    /// {selfie: …}, [sends a photo of …], [Photo description: …]. An unclosed one runs to the end.
    static let bracketMarker = "[\\[\\(\\{]\\s*\\**\\s*(?:photo|image|pic|picture|selfie|snapshot|sends? (?:you |him )?(?:a |another )?(?:photo|pic|picture|selfie|snap))\\b[^\\]\\)\\}]*[\\]\\)\\}]?"
    /// Roleplay narration about the photo: *sends you a selfie in …*, *snaps a pic of …*.
    static let narratedMarker = "(?<![^\\s])\\*(?=\\S)[^*\\n]*\\b(?:photo|pic|picture|selfie|snapshot)s?\\b[^*\\n]*\\*?"
    /// A whole line that is a description: "Photo: …", "Image description: …", "Prompt: …".
    static let lineMarker = "(?m)^\\s*\\**\\s*(?:photo|image|picture|selfie|scene|prompt)(?: description)?\\s*\\**\\s*:.*$"

    /// Her reply described a photo in words: turn it into the hidden image prompt.
    public static func sceneFromReplyInstruction(_ reply: String) -> String {
        """
        You just told him about a photo you're sending: "\(reply)". Answer in exactly these five lines and nothing else.
        \(slotLines)
        PHOTO: a short visual description of that photo, under 25 words: outfit, setting, pose and lighting, \
        with no framing words. It shows you as the adult woman you are. He never sees these lines.
        TEXT: the short message you send with it, in your own voice, one line under 15 words. It does not \
        describe the photo, since he can see it.
        """
    }

    /// Splits a reply into its text and the photo description, if any. Every description-like part is
    /// removed from the text (he never sees a description); the first one is the photo.
    public static func extractMarker(_ reply: String) -> (text: String, photo: String?) {
        var text = reply
        var photo: String?
        for pattern in [bracketMarker, lineMarker, narratedMarker] {
            while let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                let found = cleanDescription(String(text[range]))
                // Narration only counts as sending a photo when she sends or takes one
                // ("*looks at your photo*" is just removed).
                let sends = pattern != narratedMarker
                    || found.range(of: "\\b(sends?|sending|snaps?|takes?|taking|attach(es)?|here'?s)\\b", options: [.regularExpression, .caseInsensitive]) != nil
                if photo == nil, sends, !found.isEmpty { photo = found }
                text.removeSubrange(range)
            }
        }
        text = text.replacingOccurrences(of: "[ \\t]+\\n", with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), photo)
    }

    static func cleanDescription(_ raw: String) -> String {
        var d = raw
        d = d.replacingOccurrences(of: "^[\\s\\[\\(\\{*]+", with: "", options: .regularExpression)
        d = d.replacingOccurrences(of: "[\\s\\]\\)\\}*]+$", with: "", options: .regularExpression)
        d = d.replacingOccurrences(
            of: "^(?:photo|image|pic|picture|selfie|snapshot|scene|prompt)(?: description)?\\s*:\\s*",
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        return d.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What the chat shows while her reply streams: no description, and no half-written opener
    /// ("[pho", "*sends") that might turn into one. It appears once it is clearly ordinary text.
    public static func visibleWhileStreaming(_ partial: String) -> String {
        var text = extractMarker(partial).text
        if let open = text.lastIndex(where: { "[({".contains($0) }) {
            let tail = text[text.index(after: open)...]
            if !tail.contains(where: { "])}".contains($0) }) && tail.count < 40 && !tail.contains("\n") {
                text = String(text[..<open])
            }
        }
        if text.filter({ $0 == "*" }).count % 2 == 1, let open = text.lastIndex(of: "*") {
            let tail = text[text.index(after: open)...]
            if tail.count < 40 && !tail.contains("\n") { text = String(text[..<open]) }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A short caption for a photo she sends, written separately from the hidden image prompt.
    public static func captionInstruction(scene: String) -> String {
        """
        You are sending him a photo of yourself. What it shows (he can see the photo, so do not describe \
        it): \(scene). Write only the short message you send with it, in your own voice: one line, under \
        15 words, playful or warm, the way you text. No brackets, no quotes, no description of the photo.
        """
    }

    /// Cleans the model's caption: one line, no description markers or quotes, at most 140 characters.
    /// Nil when nothing usable is left (or it mentions a minor).
    public static func cleanCaption(_ raw: String) -> String? {
        var text = extractMarker(raw).text
        text = text.split(separator: "\n").first.map(String.init) ?? ""
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’"))
        if text.count > 140 { text = String(text.prefix(140)).trimmingCharacters(in: .whitespaces) + "…" }
        if text.isEmpty || mentionsMinor(text) { return nil }
        return text
    }
}

/// How a detail shot is framed: a medium close-up on the part he named, with about one neighboring
/// region in frame for context and a natural camera angle, never only the part on its own and never
/// forced onto her face. Neutral anatomy only; his own extra words get the generic framing.
public enum DetailFraming {
    struct Frame { let region: String; let angle: String }

    static let map: [String: Frame] = {
        let hands = Frame(region: "her hands, wrists and forearms", angle: "seen from slightly above")
        let feet = Frame(region: "her feet, ankles and lower legs", angle: "low camera angle")
        let legs = Frame(region: "her legs from the hips down", angle: "side angle")
        let arms = Frame(region: "her arm and shoulder, part of her upper body", angle: "three-quarter angle")
        let shoulders = Frame(region: "her shoulder, neck and collarbone, upper back and upper arm", angle: "three-quarter back view, face partly out of frame")
        let neck = Frame(region: "her neck, collarbone and shoulders", angle: "jawline at the top edge, face out of frame")
        let back = Frame(region: "her back from the shoulders to the waist", angle: "back view")
        let waist = Frame(region: "her waist and hips, from the ribs to the thighs", angle: "front three-quarter angle")
        let tattoo = Frame(region: "her tattoo and the body around it", angle: "natural angle")
        let knees = Frame(region: "her knees and lower thighs", angle: "low camera angle")
        return [
            "hands": hands, "hand": hands, "fingers": hands, "nails": hands,
            "feet": feet, "foot": feet, "toes": feet,
            "legs": legs, "leg": legs,
            "arms": arms, "arm": arms,
            "shoulders": shoulders, "neck": neck, "back": back,
            "waist": waist, "hips": waist,
            "tattoo": tattoo,
            // Only from a typed "knee focus" or "close-up of your knees": "on her knees" is a pose, not a crop.
            "knees": knees, "knee": knees,
        ]
    }()

    /// Parts of her lower face that get their own close-up (the rest of her face is an ordinary close-up).
    public static let lowerFace: Set<String> = ["lips", "lip", "mouth"]

    public static func isLowerFace(_ part: String) -> Bool { lowerFace.contains(part.lowercased().trimmingCharacters(in: .whitespaces)) }

    /// The "<part> focus" tag the illustrated models were trained on ("foot focus", "hand focus", "leg focus").
    static func focusTag(_ part: String) -> String {
        let p = part.lowercased().trimmingCharacters(in: .whitespaces)
        let singular: [String: String] = ["feet": "foot", "toes": "foot", "hands": "hand", "fingers": "hand", "nails": "hand",
                                          "legs": "leg", "arms": "arm", "shoulders": "shoulder", "hips": "hip",
                                          "knees": "knee"]
        if let one = singular[p] { return one + " focus" }
        return p + " focus"
    }

    /// Prompt words for a detail shot: the close-up tag, the part's focus tag and "head out of frame" first (the
    /// tags the models know), so her face doesn't pull the camera up. `zoom` +1 tighter, -1 more of her body.
    /// (Before: "medium close-up, her X and the body around it", which the models read as a normal portrait.)
    public static func keywords(part: String, zoom: Int = 0) -> String {
        // Her lips or mouth: "head out of frame" would cut away the part itself, and the models answered that
        // contradiction with a normal head-and-shoulders portrait. "Eyes out of frame" keeps the lower face only.
        if isLowerFace(part) {
            if zoom > 0 { return "extreme close-up, lips, eyes out of frame, lower face" }
            if zoom < 0 { return "lips, eyes out of frame, lower face, chin and neck" }
            return "close-up, lips, eyes out of frame, lower face"
        }
        let frame = map[part.lowercased()] ?? Frame(region: "her \(part)", angle: "natural angle")
        let focus = focusTag(part)
        if zoom > 0 { return "extreme close-up, \(focus), \(part), head out of frame" }
        if zoom < 0 { return "\(focus), head out of frame, \(frame.region), \(frame.angle)" }
        return "close-up, \(focus), \(part), head out of frame, \(frame.angle)"
    }
}
