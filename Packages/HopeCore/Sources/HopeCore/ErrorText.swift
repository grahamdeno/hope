/// One way to word an error (design review 2, N5): a plain sentence up front, the system's own words kept
/// apart so the screen shows them only behind Details.
public enum ErrorText {
    /// Invisible separator between the plain sentence and the system detail.
    public static let marker = "\u{2063}"

    /// "She couldn't answer." + the system text, kept apart.
    public static func compose(_ plain: String, detail: String?) -> String {
        guard let detail, !detail.isEmpty else { return plain }
        return plain + marker + detail
    }

    /// The plain sentence and the detail (nil when there is none). Text without the marker is all plain.
    public static func split(_ text: String) -> (plain: String, detail: String?) {
        guard let range = text.range(of: marker) else { return (text, nil) }
        let detail = String(text[range.upperBound...])
        return (String(text[..<range.lowerBound]), detail.isEmpty ? nil : detail)
    }
}
