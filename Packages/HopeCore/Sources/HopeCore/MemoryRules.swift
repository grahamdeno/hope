import Foundation

/// When the app asks the model to update memory, and how it reads the answers.
public enum MemoryRules {
    /// A running summary is written after every 20 turns.
    public static let summaryEvery = 20
    /// Facts are checked every few turns so they are picked up as they come up.
    public static let factsEvery = 4

    /// A turn is one message from Graham and her reply.
    public static func shouldSummarize(completedTurns: Int) -> Bool {
        completedTurns > 0 && completedTurns % summaryEvery == 0
    }

    public static func shouldExtractFacts(completedTurns: Int) -> Bool {
        completedTurns > 0 && completedTurns % factsEvery == 0
    }

    public static func summaryInstruction(previous: String, userName: String) -> String {
        """
        Write an updated running summary of your relationship with \(userName) and of recent events, \
        in the third person, under 250 words. Keep what still matters from the previous summary and \
        add what happened since. Reply with the summary only.

        Previous summary:
        \(previous.isEmpty ? "(none yet)" : previous)
        """
    }

    public static func factsInstruction(known: [String], userName: String) -> String {
        """
        From the conversation above, list new lasting facts worth remembering about \(userName), \
        you, or your life together (names, dates, preferences, plans, events). Skip anything already \
        known. One fact per line, each starting with "- ". If there is nothing new, reply NONE.

        Already known:
        \(known.isEmpty ? "(nothing yet)" : known.map { "- \($0)" }.joined(separator: "\n"))
        """
    }

    /// Reads a fact list reply. Drops duplicates (case-insensitive) and anything already known.
    public static func parseFacts(_ reply: String, known: [String]) -> [String] {
        var seen = Set(known.map { $0.lowercased().trimmed })
        var out: [String] = []
        for raw in reply.split(whereSeparator: \.isNewline) {
            var line = String(raw).trimmed
            guard line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") else { continue }
            line = String(line.dropFirst(2)).trimmed
            guard !line.isEmpty, line.uppercased() != "NONE", line.count <= 300, !ChildrenGuard.blocksText(line) else { continue }
            let key = line.lowercased()
            if seen.insert(key).inserted { out.append(line) }
        }
        return out
    }
}
