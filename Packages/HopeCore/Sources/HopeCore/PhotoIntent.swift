import Foundation

/// Recognises when Graham asks her for a photo in plain text, so she reliably sends one without a
/// separate button. Neutral wording only: it looks for a request cue plus a word for a photo, or
/// "show me / let me see you", and ignores negations ("don't send a photo").
public enum PhotoIntent {
    static let photoNouns = "pic|pics|picture|pictures|photo|photos|photograph|selfie|selfies|snapshot|snap"
    static let requestCues = "send|show|see|take|snap|share|give|get|want|wanna|need|post|drop|another|more|pls|please|plz"

    /// Added to his turn when he asks, so her reply ends with the photo line.
    public static let turnHint = "[He is asking you for a photo of yourself. Send one now: end your message with the [photo: ...] line.]"

    /// "don't send a pic", "no more photos", "stop sending selfies": he is saying no to a photo.
    public static func isNegated(_ text: String) -> Bool {
        let lower = " " + text.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        return lower.range(of: "\\b(don't|dont|do not|no|stop|never|quit)\\s+((?!and\\b|then\\b|just\\b|but\\b)[a-z']+\\s+){0,2}(\(photoNouns)|send|sending|show|showing|take|taking)\\b", options: .regularExpression) != nil
    }

    public static func isRequest(_ text: String) -> Bool {
        let lower = " " + text.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }

        // "don't send a pic", "no more photos", "stop sending selfies", "I don't want a photo".
        // The negation has to govern the photo words directly: at most two words in between, no
        // comma and no "and", so "don't be shy, send me a pic" and "stop teasing and send a photo"
        // are still requests.
        if isNegated(text) { return false }
        let noun = has("\\b(\(photoNouns))\\b")
        // "send me a pic", "can I see a photo", "another selfie?", "pic?"
        if noun && (has("\\b(\(requestCues))\\b") || has("\\b(can|could|would|will) (i|you)\\b") || has("\\b(let me|lemme|i'd love|i would love)\\b")) {
            return true
        }
        if noun && lower.trimmingCharacters(in: .whitespaces).hasSuffix("?") && lower.split(separator: " ").count <= 6 {
            return true
        }
        // A bare "selfie", "pic of you", "a photo for me": short and about a photo, not a compliment
        // on one she already sent ("nice pic", "love that photo").
        let words = lower.split { !$0.isLetter && $0 != "'" }
        if noun && words.count <= 4
            && !has("\\b(nice|great|cute|love|loved|lovely|beautiful|gorgeous|hot|amazing|wow|that|this|those|these|the|your|my|old|saw)\\b") {
            return true
        }
        // "send me one", "send another", "send something"
        if has("\\b(send|sending)( me| us)? (one|another|something|it|more)\\b") { return true }
        // "show me your new dress", "let me see", "show me" (but not "show me how", "show me what you mean")
        if has("\\b(show me|let me see|lemme see|let me look)\\b") && !has("\\b(show me|let me see|lemme see) (how|why|where|when|what you mean|the way|the link|the code|the recipe)\\b") {
            return true
        }
        // "what are you wearing? show me" and "can i see what you're wearing"
        if has("\\bwhat (are you|you're|you are|r u) wearing\\b") && has("\\b(show|see|pic|photo|selfie|picture)\\b") { return true }
        // "show me you", "let me see you", "I want to see you", "show yourself"
        if has("\\b(show me|let me see|lemme see|can i see|could i see|wanna see|want to see|i'd love to see|show) (you|yourself|what you('re| are) wearing|your (outfit|look|face|smile))\\b") {
            return true
        }
        return false
    }
}

extension PhotoIntent {
    /// Her free reply describes a photo she's sending, without the [photo: …] line
    /// ("here's a selfie of me in…", "*sends you a pic*", "in this photo I'm…").
    public static func describesPhoto(_ reply: String) -> Bool {
        let lower = reply.lowercased().replacingOccurrences(of: "’", with: "'")
        let patterns = [
            "\\bhere'?s (a|my|another|the|your|one more|a little) (\(photoNouns))\\b",
            "\\bhere (is|are) (a|my|another|the|some) (\(photoNouns))\\b",
            "\\b(sends?|sending|sent|attach(es|ed|ing)?|snaps?|snapped|took|takes|taking|taken)( you| him)?( a| another| this| the| my)? (quick |little |cheeky |new )?(\(photoNouns))\\b",
            "\\b(\(photoNouns)) of me\\b",
            "\\bin (this|the) (\(photoNouns))\\b",
        ]
        return patterns.contains { lower.range(of: $0, options: .regularExpression) != nil }
    }
}
