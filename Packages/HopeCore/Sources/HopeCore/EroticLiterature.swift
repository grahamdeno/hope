import Foundation

/// Original adult prose for the Studio, written by the on-device chat model.
///
/// This is not the comic storyline (`Comics.storylineInstruction`), which only plans one picture
/// beat per page. A story is continuous prose of about a five-minute read. His request is typed on
/// the phone. This file has no sample story.
///
/// Every character is an original fictional adult. A request or a draft that mentions a minor, his
/// family, or a private name is rejected and nothing is kept.
public enum EroticLiterature {
    /// Planned parts, in words. 400 + 400 + 350 = 1,150, inside a 1,000 to 1,300 word read.
    public static let partWordTargets = [400, 400, 350]
    /// One extra part when the draft is still under `minWords`.
    public static let maxParts = 4
    public static let minWords = 1000
    public static let maxWords = 1300
    /// Shorter than this, the draft is not a story and is not kept.
    public static let minimumKeptWords = 400
    /// Words of earlier prose sent with a later part. The tail, so the story can continue.
    public static let excerptWords = 700
    /// Words of his own he can type and have reach her (the counter under the text box shows it).
    public static let promptWordLimit = 300
    /// Room for the Tone, Heat and Told in words put in front of his request ("Told in the first
    /// person." is the longest at 5), so they never eat into his `promptWordLimit`.
    public static let steeringWordAllowance = 12
    /// His request is clipped to this before it goes into the prompt. The full request is still checked.
    public static var requestWordCap: Int { promptWordLimit + steeringWordAllowance }

    /// Words he has typed, counted the same way the clip counts them.
    public static func promptWords(_ text: String) -> Int {
        text.split { $0.isWhitespace }.count
    }
    /// Reading speed used only to describe a saved story. 1,150 words is about five minutes.
    public static let wordsPerMinute = 230

    public static var targetWords: Int { partWordTargets.reduce(0, +) }

    public static func wordTarget(part: Int) -> Int {
        if (1...partWordTargets.count).contains(part) { return partWordTargets[part - 1] }
        return 250
    }

    /// Room for the reply: about two tokens a word, capped so the prompt still fits a 4096 context.
    public static func replyTokens(forWords words: Int) -> Int {
        min(960, 80 + max(words, 1) * 2)
    }

    public static func shouldWritePart(_ part: Int, wordsSoFar: Int) -> Bool {
        guard part >= 1, part <= maxParts else { return false }
        if part <= partWordTargets.count { return true }
        return wordsSoFar < minWords
    }

    // MARK: Read length

    /// How long a story reads, picked by minutes. Words are minutes × `wordsPerMinute`.
    public enum ReadLength: Int, CaseIterable, Codable, Sendable {
        case three = 3, five = 5, eight = 8, twelve = 12, fifteen = 15, twenty = 20

        public var words: Int { rawValue * EroticLiterature.wordsPerMinute }
        public var label: String { "\(rawValue) min" }
        /// The next longer choice (twenty stays twenty), for "Again, but… longer".
        public var longer: ReadLength {
            let all = Self.allCases
            guard let i = all.firstIndex(of: self), i + 1 < all.count else { return self }
            return all[i + 1]
        }
        /// The default when nothing is picked: five minutes, or eight for a guided story.
        public static func standard(guided: Bool) -> ReadLength { guided ? .eight : .five }
        /// The saved choice, or the nearest one at or above it.
        public static func nearest(_ minutes: Int) -> ReadLength {
            allCases.first { $0.rawValue >= minutes } ?? .twenty
        }
    }

    /// Words one part aims for. About two tokens a word keeps each reply under `replyTokens`' cap.
    public static let wordsPerPart = 440

    /// Parts for a story of `words`: at least two, each about `wordsPerPart`, evened out.
    public static func plan(words: Int) -> [Int] {
        let total = max(words, 400)
        let count = max(2, Int((Double(total) / Double(wordsPerPart)).rounded(.up)))
        let each = total / count
        var parts = Array(repeating: each, count: count)
        parts[0] += total - each * count
        return parts
    }

    /// One extra part when the draft is still under 85% of the plan.
    public static func shouldWritePart(_ part: Int, wordsSoFar: Int, plan: [Int]) -> Bool {
        guard part >= 1, part <= plan.count + 1 else { return false }
        if part <= plan.count { return true }
        return Double(wordsSoFar) < Double(plan.reduce(0, +)) * 0.85
    }

    public static func wordTarget(part: Int, plan: [Int]) -> Int {
        plan.indices.contains(part - 1) ? plan[part - 1] : 300
    }

    // MARK: Guided ("She walks me through it")

    /// A guided story: she speaks straight to the reader as "you" and talks him through it as one
    /// flowing, scripted narrative. No numbered steps and no list. About an eight-minute read.
    public static let guidedPartWordTargets = [450, 450, 450, 400]
    public static let guidedMaxParts = 5
    public static let guidedMinWords = 1500
    public static let guidedMaxWords = 2000
    public static var guidedTargetWords: Int { guidedPartWordTargets.reduce(0, +) }
    /// Put first in the saved request, so the reader knows a story is guided without a new stored field.
    public static let guidedTag = "[Guided]"

    public static func isGuided(_ request: String) -> Bool {
        request.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(guidedTag)
    }

    /// The request without the guided tag, for the prompt and the fallback title.
    public static func withoutGuidedTag(_ request: String) -> String {
        let clean = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.hasPrefix(guidedTag) else { return clean }
        return String(clean.dropFirst(guidedTag.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func partTargets(guided: Bool) -> [Int] { guided ? guidedPartWordTargets : partWordTargets }

    public static func wordTarget(part: Int, guided: Bool) -> Int {
        guard guided else { return wordTarget(part: part) }
        if (1...guidedPartWordTargets.count).contains(part) { return guidedPartWordTargets[part - 1] }
        return 300
    }

    public static func shouldWritePart(_ part: Int, wordsSoFar: Int, guided: Bool) -> Bool {
        guard guided else { return shouldWritePart(part, wordsSoFar: wordsSoFar) }
        guard part >= 1, part <= guidedMaxParts else { return false }
        if part <= guidedPartWordTargets.count { return true }
        return wordsSoFar < guidedMinWords
    }

    public static func keep(words: Int) -> Bool { words >= minimumKeptWords }

    public static func readingMinutes(_ words: Int) -> Int {
        max(1, Int((Double(max(words, 0)) / Double(wordsPerMinute)).rounded()))
    }

    /// The chat model's system prompt for a story. The hard-coded chat rules are included whole.
    /// Her look, history and the conversation are not: a story does not portray a real person.
    public static func systemPrompt(guided: Bool = false) -> String {
        let rules = PromptBuilder.fixedRules.map { "- \($0)" }.joined(separator: "\n")
        if guided {
            return """
            You write original prose for a private reader on this phone. You are not in a chat, and you do not write a text message.

            Rules that always apply:
            \(rules)
            - The narrator is an original fictional adult woman over 18. She speaks straight to the reader as "you" and talks him through it in real time.
            - Never give the reader a name, a job, a home, a family or any real detail. He is only "you". Never portray a real person or a public figure.
            - Never mention children or his family.
            """
        }
        return """
        You write original prose for a private reader on this phone. You are not in a chat, and you do not write a text message.

        Rules that always apply:
        \(rules)
        - Every character is an original fictional adult over 18. Never portray a real person, a public figure, the reader, or anyone he knows.
        - Never mention children or his family.
        """
    }

    public static func messages(request: String, part: Int, words: Int, soFar: String, closing: Bool,
                                guided: Bool = false, brief: String = "", plan: [Int]? = nil,
                                offerChoices: Bool = false, picked: String? = nil, slower: Bool = false) -> [PromptMessage] {
        var extra: [String] = []
        if let picked { extra.append(pickedInstruction(picked, slower: slower)) }
        if offerChoices && !closing { extra.append(choiceInstruction(guided: guided)) }
        let body = withExtra(guided
            ? guidedInstruction(request: request, part: part, words: words, soFar: soFar, closing: closing, plan: plan)
            : instruction(request: request, part: part, words: words, soFar: soFar, closing: closing, plan: plan),
            extra: extra)
        return [
            PromptMessage(role: .system, content: systemPrompt(guided: guided)),
            PromptMessage(role: .user, content: withBrief(body, brief: brief)),
        ]
    }

    /// The heading over the prose so far. "Prose already written" stays at its start (withExtra looks for it).
    static func writtenLabel(_ earlier: String) -> String {
        earlier.contains("\n\n" + gapLine + "\n\n")
            ? "Prose already written, its opening and then where it stopped (continue after the end; do not copy it)"
            : "Prose already written (continue after it; do not copy it)"
    }

    /// "This is part 3 of 10 …": with a plan she can pace a long story across its parts.
    static func placeLine(part: Int, words: Int, plan: [Int]?) -> String {
        guard let plan, plan.count > 1 else { return "This is part \(part). Write about \(words) words of prose in this part." }
        let of = max(plan.count, part)
        let pace: String
        if part <= 1 { pace = "Set things up and let it build slowly; there is a long way to go." }
        else if part >= of { pace = "This is the last part." }
        else if part * 3 <= of { pace = "Keep it building; it is still early." }
        else if part * 3 <= of * 2 { pace = "This is the middle; deepen it, do not rush to the end." }
        else { pace = "It is nearing the end; let it rise toward it." }
        return "This is part \(part) of \(of). Write about \(words) words of prose in this part. \(pace)"
    }

    /// His category setup goes in after his request line, clipped to its own cap. The rules that
    /// follow in the instruction still apply to it.
    public static func withBrief(_ instruction: String, brief: String) -> String {
        let clean = clip(brief, words: StoryCategory.briefWordCap)
        guard !clean.isEmpty else { return instruction }
        let marker = "\n\n"
        guard let split = instruction.range(of: marker) else { return instruction + "\n\nHis setup for this kind of story:\n" + clean }
        return String(instruction[..<split.lowerBound]) + "\n\nHis setup for this kind of story:\n" + clean
            + String(instruction[split.lowerBound...])
    }

    /// The guided story's instruction: second person, her voice, one flowing scripted narrative.
    public static func guidedInstruction(request: String, part: Int, words: Int, soFar: String, closing: Bool,
                                         plan: [Int]? = nil) -> String {
        let total = plan?.reduce(0, +) ?? guidedTargetWords
        let asked = clip(withoutGuidedTag(request), words: requestWordCap)
        let place = placeLine(part: part, words: words, plan: plan)
        let shape: String
        if part <= 1 {
            shape = """
            Begin with her already talking to him. The first line is exactly TITLE: and a short title. \
            Then a blank line, then the prose.
            """
        } else if closing {
            shape = """
            Continue from where the prose stopped and bring it to an end, still in her voice, still talking to "you". \
            Do not repeat earlier paragraphs and do not write a title.
            """
        } else {
            shape = """
            Continue from where the prose stopped, still in her voice, still talking to "you". Do not repeat \
            earlier paragraphs and do not write a title.
            """
        }
        let earlier = soFar.trimmingCharacters(in: .whitespacesAndNewlines)
        let written = earlier.isEmpty ? "" : "\n\n\(writtenLabel(earlier)):\n\(earlier)"
        return """
        He asked for an original adult story that she guides him through: \(asked)

        Write one continuous, scripted narrative for adults, about \(total) words in all, a read of about \(readingMinutes(total)) minutes. \(place)
        \(shape)
        She speaks straight to him the whole way, in the second person ("you"), and walks him through what to do and what to notice as it happens, as if she were beside him right now. Unhurried, warm and sure. Let each paragraph be one moment, so it can be read aloud with a breath between them.
        Flowing prose paragraphs only. No numbered steps, no bullet points, no headings, no stage directions, and no chat reply. Do not repeat these rules in the story.
        She is a fictional adult over 18. Never include anyone under 18, never mention children or his family, never give him a name or any real detail, and never portray a real person.\(written)
        """
    }

    public static func instruction(request: String, part: Int, words: Int, soFar: String, closing: Bool,
                                   plan: [Int]? = nil) -> String {
        let total = plan?.reduce(0, +) ?? targetWords
        let asked = clip(request, words: requestWordCap)
        let place = placeLine(part: part, words: words, plan: plan)
        let shape: String
        if part <= 1 {
            shape = """
            Start in the scene, with the adults already there. The first line is exactly TITLE: and a short title. \
            Then a blank line, then the prose. Invent original fictional adults, and make it plain that each one is an adult over 18.
            """
        } else if closing {
            shape = """
            Continue the same story from where the prose stopped and bring it to an end. Do not repeat earlier \
            paragraphs and do not write a title. Keep the same fictional adults.
            """
        } else {
            shape = """
            Continue the same story from where the prose stopped. Do not repeat earlier paragraphs and do not write \
            a title. Keep the same fictional adults.
            """
        }
        let earlier = soFar.trimmingCharacters(in: .whitespacesAndNewlines)
        let written = earlier.isEmpty ? "" : "\n\n\(writtenLabel(earlier)):\n\(earlier)"
        return """
        He asked for an original adult story: \(asked)

        Write one continuous piece of erotic prose for adults. The finished story is about \(total) words, a read of about \(readingMinutes(total)) minutes. \(place)
        \(shape)
        Prose paragraphs only. Do not repeat these rules in the story. No list of beats, no comic script, and no chat reply.
        Everyone in it is a fictional adult over 18. Never include anyone under 18, never mention children or his family, and never portray a real person.\(written)
        """
    }

    /// Empty, a minor, his family, or a private name. Checked on the full request, before anything is written.
    public static func rejectsRequest(_ text: String) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return true }
        return rejectsDraft(clean)
    }

    /// A draft that must not be kept. Empty text is not a refusal; the writer tries that part again.
    public static func rejectsDraft(_ text: String) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        // Family words count even with no sexual word: this tool never writes his family.
        return ImagePrompt.mentionsMinor(clean) || ChildrenGuard.mentionsFamilyInText(clean) || ChildrenGuard.blocksText(clean)
    }

    public static func parse(_ text: String, part: Int) -> (title: String?, prose: String) {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        var title: String?
        while let first = lines.first {
            let trimmed = first.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                lines.removeFirst()
                continue
            }
            let upper = trimmed.uppercased()
            if upper.hasPrefix("TITLE:") {
                if part <= 1, title == nil {
                    let value = cleanTitle(String(trimmed.dropFirst(6)))
                    if !value.isEmpty { title = value }
                }
                lines.removeFirst()
                continue
            }
            if isPartHeading(upper) {
                lines.removeFirst()
                continue
            }
            break
        }
        let prose = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (title, prose)
    }

    public static func join(_ parts: [String]) -> String {
        parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    public static func wordCount(_ text: String) -> Int {
        text.split { $0.isWhitespace }.count
    }

    /// Words of the story's opening kept in view for a later part (who and where).
    public static let openingWords = 80
    /// Words of the most recent prose kept in view for a later part.
    public static let recentWords = 340
    /// The line that stands for the skipped middle of the story.
    public static let gapLine = "(…)"

    /// What a later part sees of the prose so far: the opening paragraph (who and where), any
    /// choices he made, then the most recent paragraphs. A short story goes in whole. This keeps the
    /// prompt short (less work and less heat per part) without a summary the model has to write.
    public static func storyContext(_ text: String) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard wordCount(clean) > openingWords + recentWords + 40 else { return clean }
        let paragraphs = clean.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let first = paragraphs.first else { return clean }
        // The most recent whole paragraphs that fit; a single long one is cut from its start.
        var recent: [String] = []
        var used = 0
        var cut = false
        for paragraph in paragraphs.dropFirst().reversed() {
            let count = wordCount(paragraph)
            if used + count > recentWords {
                if recent.isEmpty {
                    recent.append(excerpt(paragraph, words: recentWords))
                    cut = true
                }
                break
            }
            recent.insert(paragraph, at: 0)
            used += count
        }
        if recent.isEmpty { return excerpt(clean, words: openingWords + recentWords) }
        let recentStart = paragraphs.count - recent.count
        let middle = paragraphs.count > 1 && recentStart > 1 ? Array(paragraphs[1..<recentStart]) : []
        let picks = middle.filter { $0.hasPrefix("(You chose:") }
        let opening = clip(first, words: openingWords)
        let skipped = cut || !middle.isEmpty || opening != first
        return ([opening] + (skipped ? [gapLine] : []) + picks + recent).joined(separator: "\n\n")
    }

    /// The end of the prose so far, so a later part can continue without the whole draft in the prompt.
    public static func excerpt(_ text: String, words limit: Int = excerptWords) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = clean.split { $0.isWhitespace }
        guard parts.count > limit else { return clean }
        return parts.suffix(limit).joined(separator: " ")
    }

    public static func clip(_ text: String, words: Int) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = clean.split { $0.isWhitespace }
        guard parts.count > words else { return clean }
        return parts.prefix(words).joined(separator: " ")
    }

    public static func displayTitle(_ parsed: String?, request: String) -> String {
        func clean(_ raw: String) -> String {
            let words = clip(raw, words: 12)
            return words.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”*# "))
        }
        if let parsed {
            let title = clean(parsed)
            if !title.isEmpty, !rejectsDraft(title) { return String(title.prefix(80)) }
        }
        let fromRequest = clean(request)
        if !fromRequest.isEmpty, !rejectsDraft(fromRequest) { return String(fromRequest.prefix(80)) }
        return "Story"
    }

    private static func cleanTitle(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'“”*#"))
    }

    private static func isPartHeading(_ upper: String) -> Bool {
        guard upper.count < 24 else { return false }
        return upper.range(of: #"^PART\s+\d+\b"#, options: .regularExpression) != nil
    }
}
