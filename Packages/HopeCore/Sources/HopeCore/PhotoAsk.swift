import Foundation

/// The chat's camera button (his rule): a photo comes only when he arms it and sends a message. The
/// message he sends armed is the photo request; with the button off, the chat never makes a photo.
public enum PhotoAsk {
    /// How many armed messages are remembered (Retry and queued replies still know which ones they were).
    public static let kept = 20

    /// Sent when he taps Send with the button armed and nothing typed.
    public static let plainRequest = "Send me a photo"

    /// What his armed message asks for. Empty text asks for any photo.
    public static func request(_ text: String) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? plainRequest : clean
    }

    /// What Send sends: his words, or the plain request when he armed the button and typed nothing.
    /// Nil when there is nothing to send.
    public static func outgoing(_ draft: String, armed: Bool) -> String? {
        let clean = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty { return clean }
        return armed ? plainRequest : nil
    }

    /// Her reply described a photo as if she were sending one, but he didn't ask: written again in words.
    public static let wordsOnlyInstruction = """
    Write your reply to his last message again, in your own voice, in words only. You are not sending a \
    photo right now, so don't describe one, offer one or say one is coming. Answer what he actually said. \
    Write only the reply.
    """
}
