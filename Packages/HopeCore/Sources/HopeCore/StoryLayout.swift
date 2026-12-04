import Foundation

/// Turns a saved story's text into what the reader shows: paragraphs and scene breaks, without the
/// model's leftovers (Markdown marks, a repeated title, "Part 2" headings).
public enum StoryLayout {
    public enum Block: Equatable, Sendable {
        case paragraph(String)
        case sceneBreak
    }

    public static func blocks(_ body: String, title: String = "") -> [Block] {
        let text = body.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        // Blank lines mark paragraphs when there are any; otherwise every line is one.
        let usesBlankLines = text.contains("\n\n")
        var chunks: [String] = []
        var current: [String] = []
        func flush() {
            if !current.isEmpty { chunks.append(current.joined(separator: " ")) }
            current = []
        }
        for line in lines {
            if line.isEmpty || isSceneBreak(line) || !usesBlankLines {
                flush()
                if isSceneBreak(line) { chunks.append("***") } else if !line.isEmpty { chunks.append(line) }
            } else {
                current.append(line)
            }
        }
        flush()

        let wantedTitle = normalized(title)
        var result: [Block] = []
        for (index, chunk) in chunks.enumerated() {
            if chunk == "***" {
                // Never two in a row, and never at the start or the end.
                if let last = result.last, last != .sceneBreak { result.append(.sceneBreak) }
                continue
            }
            let clean = cleaned(chunk)
            guard !clean.isEmpty else { continue }
            if index == 0 || result.isEmpty {
                if !wantedTitle.isEmpty && normalized(clean) == wantedTitle { continue }
                if clean.uppercased().hasPrefix("TITLE:") { continue }
            }
            if isPartHeading(clean) { continue }
            result.append(.paragraph(clean))
        }
        while result.last == .sceneBreak { result.removeLast() }
        return result
    }

    static func isSceneBreak(_ line: String) -> Bool {
        let marks = line.filter { !$0.isWhitespace }
        guard marks.count >= 3 else { return false }
        return marks.allSatisfy { "*-_~#=⁂•".contains($0) }
    }

    static func isPartHeading(_ text: String) -> Bool {
        let upper = text.uppercased()
        guard text.count <= 24 else { return false }
        return upper.hasPrefix("PART ") || upper.hasPrefix("CHAPTER ")
    }

    /// Markdown heading marks, bold and italic stars and stray underscores come off.
    static func cleaned(_ text: String) -> String {
        var line = text
        while line.hasPrefix("#") { line.removeFirst() }
        line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "")
        if line.hasPrefix("*") && line.hasSuffix("*") && line.count > 2 { line = String(line.dropFirst().dropLast()) }
        return line.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    static func normalized(_ text: String) -> String {
        cleaned(text).lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
