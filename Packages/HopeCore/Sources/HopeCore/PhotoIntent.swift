import Foundation

/// Recognises when Graham asks her for a photo in plain text, so she reliably sends one without a
/// separate button. Neutral wording only: it looks for a request cue plus a word for a photo, or
/// "show me / let me see you", and ignores negations ("don't send a photo").
public enum PhotoIntent {
    static let photoNouns = "pic|pics|picture|pictures|photo|photos|photograph|selfie|selfies|snapshot|snap"
    static let requestCues = "send|show|see|take|snap|share|give|get|want|wanna|need|post|drop|another|more"

    /// Added to his turn when he asks, so her reply ends with the photo line.
    public static let turnHint = "[He is asking you for a photo of yourself. Send one now: end your message with the [photo: ...] line.]"

    public static func isRequest(_ text: String) -> Bool {
        let lower = " " + text.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }

        // "don't send a pic", "no more photos", "stop sending selfies"
        if has("\\b(don't|dont|do not|no|stop|never|without)\\b[^.?!]{0,24}\\b(\(photoNouns)|send|sending)\\b") {
            return false
        }
        let noun = has("\\b(\(photoNouns))\\b")
        // "send me a pic", "can I see a photo", "another selfie?", "pic?"
        if noun && (has("\\b(\(requestCues))\\b") || has("\\b(can|could|would|will) (i|you)\\b") || has("\\b(let me|lemme|i'd love|i would love)\\b")) {
            return true
        }
        if noun && lower.trimmingCharacters(in: .whitespaces).hasSuffix("?") && lower.split(separator: " ").count <= 6 {
            return true
        }
        // "show me you", "let me see you", "I want to see you", "show yourself"
        if has("\\b(show me|let me see|lemme see|can i see|could i see|wanna see|want to see|i'd love to see|show) (you|yourself|what you('re| are) wearing|your (outfit|look|face|smile))\\b") {
            return true
        }
        return false
    }
}
