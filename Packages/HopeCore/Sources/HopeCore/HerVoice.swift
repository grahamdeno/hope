import Foundation

/// Her speaking voice (Graham, 2026-12-05): Kokoro-82M (Apache-2.0, hexgrad), run fully on the phone
/// through the kokoro-coreml Core ML port (Apache-2.0). The runtime bundle and a handful of female
/// voices come once from his private `voice-v1` release, each file checked against its SHA-256.
/// Nothing is sent anywhere; the voices are Kokoro's own synthetic voices, never a copy of anyone's.
///
/// Speech is made only after her reply is finished and never while her chat model is writing or a
/// photo is drawing (`VoiceGate` in the app). Pure planning here, tested on Linux.
public enum HerVoice {
    public static let tag = "voice-v1"
    public static let manifestAsset = "voice.json"
    /// The runtime bundle's own list (the Kokoro SDK reads it from the folder).
    public static let runtimeManifest = "KokoroRuntimeManifest.json"
    public static let defaultVoiceID = "af_heart"
    /// Longest stretch read aloud from one message, in characters (about a minute of speech).
    public static let maxSpokenCharacters = 1_200
    /// A neutral line for the voice list's sample buttons.
    public static let sampleLine = "Hello. This is how this voice sounds on your phone."

    public struct Option: Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        public let note: String
    }

    /// The voices offered, best rated first (Kokoro's own grades). All female, US unless noted.
    public static let options: [Option] = [
        Option(id: "af_heart", name: "Heart", note: "Warm and natural. Kokoro's best-rated voice."),
        Option(id: "af_bella", name: "Bella", note: "Bright and expressive."),
        Option(id: "af_nicole", name: "Nicole", note: "Soft and close, almost a whisper."),
        Option(id: "af_sarah", name: "Sarah", note: "Calm and clear."),
        Option(id: "af_kore", name: "Kore", note: "Gentle and even."),
        Option(id: "af_aoede", name: "Aoede", note: "Light and airy."),
        Option(id: "bf_emma", name: "Emma", note: "British, warm."),
    ]

    public static func option(_ id: String?) -> Option {
        options.first { $0.id == id } ?? options[0]
    }

    /// Speaking speeds offered (Kokoro's duration multiplier; 1 is its normal pace).
    public static let speeds: [Float] = [0.9, 1.0, 1.1, 1.2]

    /// The release's list: every file of the runtime bundle with its place in the folder, size and SHA-256.
    public struct Manifest: Codable, Sendable, Equatable {
        public let format: Int
        public let name: String
        public let voices: [String]
        public let files: [PrivateModelManifest.File]

        public init(format: Int, name: String, voices: [String], files: [PrivateModelManifest.File]) {
            self.format = format
            self.name = name
            self.voices = voices
            self.files = files
        }

        public var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

        public var problems: [String] {
            var found: [String] = []
            if format != 1 { found.append("unknown format \(format)") }
            for file in files where file.path.isEmpty || file.path.hasPrefix("/") || file.path.contains("\\")
                || file.path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == ".." || $0 == "." }) {
                found.append("bad path \(file.path)")
            }
            let paths = Set(files.map(\.path))
            if !paths.contains(HerVoice.runtimeManifest) { found.append("missing \(HerVoice.runtimeManifest)") }
            if !files.contains(where: { $0.path.hasPrefix("coreml/") }) { found.append("missing the Core ML models") }
            for id in voices where !paths.contains("voices/\(id).bin") { found.append("missing voice \(id)") }
            if !voices.contains(HerVoice.defaultVoiceID) { found.append("missing voice \(HerVoice.defaultVoiceID)") }
            return found
        }
    }

    /// The voices offered on this phone: the ones the release really has, in the order above.
    public static func available(in manifestVoices: [String]) -> [Option] {
        options.filter { manifestVoices.contains($0.id) }
    }

    // MARK: What is read aloud

    /// The words to say for one of her messages (already without her hidden photo line): no
    /// *actions* or (asides), no emoji, links or markdown marks, at most `maxSpokenCharacters`
    /// ending on a sentence when one fits. Empty when nothing is left to say.
    public static func spokenText(_ text: String) -> String {
        var s = text
        // *smiles* and **bold** stage directions; a lone * is just dropped below.
        s = s.replacingOccurrences(of: #"\*{1,2}[^*\n]{1,200}\*{1,2}"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\([^()\n]{1,120}\)"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"https?://\S+"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[*~`#>|\[\]{}]"#, with: " ", options: .regularExpression)
        var kept = String.UnicodeScalarView()
        kept.append(contentsOf: s.unicodeScalars.filter { !isEmoji($0) })
        s = String(kept)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.contains(where: { $0.isLetter || $0.isNumber }) else { return "" }
        return capped(s, at: maxSpokenCharacters)
    }

    /// Cut to `limit` characters, at the last sentence end inside it when there is one past a third.
    static func capped(_ text: String, at limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = String(text.prefix(limit))
        if let end = head.lastIndex(where: { ".!?".contains($0) }), head.distance(from: head.startIndex, to: end) > limit / 3 {
            return String(head[...end])
        }
        if let space = head.lastIndex(of: " ") { return String(head[..<space]) + "…" }
        return head + "…"
    }

    static func isEmoji(_ scalar: Unicode.Scalar) -> Bool {
        let p = scalar.properties
        if p.isEmojiPresentation { return true }
        // Variation selector, zero-width joiner, skin tones, and pictographs drawn as emoji.
        if scalar.value == 0xFE0F || scalar.value == 0x200D || (0x1F3FB...0x1F3FF).contains(scalar.value) { return true }
        return p.isEmoji && scalar.value > 0x2100 && !(0x2190...0x21FF).contains(scalar.value)
    }

    // MARK: When she reads aloud on her own

    public enum AutoReadDecision: Equatable, Sendable {
        case speak
        case skip(String)
    }

    /// Whether a reply that just finished is read aloud without a tap.
    public static func autoRead(enabled: Bool, installed: Bool, inBackground: Bool,
                                heat: ModelUpdates.Heat, text: String) -> AutoReadDecision {
        guard enabled else { return .skip("read aloud is off") }
        guard installed else { return .skip("her voice isn't downloaded") }
        guard !inBackground else { return .skip("Hope isn't on screen") }
        guard heat < .serious else { return .skip("the phone is hot") }
        guard !spokenText(text).isEmpty else { return .skip("nothing to say") }
        return .speak
    }

    /// A tap on the speaker is refused only when the phone is at its hottest.
    public static func tapAllowed(heat: ModelUpdates.Heat) -> Bool {
        heat < .critical
    }
}

// MARK: Model guide steps for her voice

extension ModelGuide {
    public struct VoiceInput: Sendable, Equatable {
        public var sizeText: String
        public var download: DownloadPhase
        /// He picked a voice on the voice list (or kept the first one with Use this voice).
        public var voiceChosen: Bool
        public var voiceName: String
        /// Speech really finished playing on this phone (a sample or one of her messages).
        public var spoke: Bool
        public var readAloud: Bool

        public init(sizeText: String, download: DownloadPhase, voiceChosen: Bool, voiceName: String, spoke: Bool, readAloud: Bool) {
            self.sizeText = sizeText
            self.download = download
            self.voiceChosen = voiceChosen
            self.voiceName = voiceName
            self.spoke = spoke
            self.readAloud = readAloud
        }
    }

    public static func voiceSteps(_ input: VoiceInput) -> [Step] {
        var steps: [Step] = []
        let ready = input.download == .ready
        switch input.download {
        case .missing:
            steps.append(Step(id: "download", title: "Download her voice",
                              detail: "About \(input.sizeText), once, from your private release. Light work; nothing else stops.",
                              mark: .now, action: .download))
        case .downloading(let fraction, let detail):
            let percent = Int((min(1, max(0, fraction)) * 100).rounded())
            steps.append(Step(id: "download", title: "Download her voice",
                              detail: "\(percent)%" + (detail.map { " · " + $0 } ?? "") + ". You can leave this screen; it keeps going.",
                              mark: .now, action: .stop))
        case .checking:
            steps.append(Step(id: "download", title: "Download her voice", detail: "Downloaded.", mark: .done))
        case .failed(let why):
            steps.append(Step(id: "download", title: "Download her voice",
                              detail: why + " Try again keeps every file that already passed its check.",
                              mark: .failed, action: .retry))
        case .ready:
            steps.append(Step(id: "download", title: "Download her voice", detail: "Downloaded.", mark: .done))
        }

        let checking = input.download == .checking
        steps.append(Step(id: "checksum", title: "Every file checked",
                          detail: ready ? "Each file matched its SHA-256 from the release."
                            : "Each file is checked against its SHA-256 as it finishes; a bad one is fetched again.",
                          mark: ready ? .done : (checking ? .now : .todo)))

        if ready && input.voiceChosen {
            steps.append(Step(id: "pick", title: "Pick her voice",
                              detail: "\(input.voiceName). Change it any time in Settings > Her voice.", mark: .done))
        } else if ready {
            steps.append(Step(id: "pick", title: "Pick her voice",
                              detail: "Play a short sample of each voice, then tap the one that sounds like her.",
                              mark: .now, action: .chooseVoice))
        } else {
            steps.append(Step(id: "pick", title: "Pick her voice", detail: "After the download.", mark: .todo))
        }

        if input.spoke && ready && input.voiceChosen {
            steps.append(Step(id: "hear", title: "Heard on this phone", detail: "Her voice played without a problem. You're all set.", mark: .done))
        } else if ready && input.voiceChosen {
            steps.append(Step(id: "hear", title: "Heard on this phone",
                              detail: "Tap the speaker under one of her messages. The first time takes a few extra seconds while the phone prepares the voice. It never runs while she's writing or a photo is drawing.",
                              mark: .now, action: .gotIt))
        } else {
            steps.append(Step(id: "hear", title: "Heard on this phone", detail: "Checked when speech first finishes playing.", mark: .todo))
        }

        steps.append(Step(id: "auto", title: "Read her replies aloud (optional)",
                          detail: input.readAloud
                            ? "On. Each new reply is read once it's finished, never on a hot phone."
                            : "Off. Turn it on in Settings > Her voice if you want every new reply read out.",
                          mark: input.readAloud ? .done : .todo, optional: true))
        return steps
    }
}
