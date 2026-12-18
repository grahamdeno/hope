import SwiftUI
import HopeCore

/// One paragraph of what she's reading. The sentence she's on is lit, and while she reads this
/// story every word can be tapped to move her there (his request): she drops what she made ahead
/// and reads on from that word.
struct ReadAlongParagraph: View {
    let index: Int
    let text: String
    var size: CGFloat = 18
    var color: Color = Color.primary.opacity(0.9)
    /// Words move her only while she's reading this text.
    var tappable = true

    var body: some View {
        let reading = ReadAloudCenter.shared
        let lit = reading.lit?.block == index ? reading.lit?.range : nil
        Text(Self.attributed(text, block: index, lit: lit, tappable: tappable && reading.isActive))
            .font(.system(size: size, design: .serif))
            .lineSpacing(size * 0.42)
            .foregroundStyle(color)
            .tint(color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.openURL, OpenURLAction { url in
                if let spot = Self.spot(url) { ReadAloudCenter.shared.move(to: spot) }
                return .handled
            })
    }

    /// The soft highlight behind the sentence she's reading.
    static let litColor = Color(red: 1, green: 0.82, blue: 0.4).opacity(0.28)
    private static let scheme = "hopeword"

    /// `text` with the lit sentence marked and, when `tappable`, each word a link to its spot.
    static func attributed(_ text: String, block: Int, lit: Range<Int>?, tappable: Bool) -> AttributedString {
        guard tappable || lit != nil else { return AttributedString(text) }
        let chars = Array(text)
        // Cut the paragraph at every word edge and the lit sentence's edges, then build it piece by
        // piece (no index arithmetic on a string that's being changed).
        var wordStart = [Int?](repeating: nil, count: chars.count)
        var cuts: Set<Int> = [0, chars.count]
        if tappable {
            for word in ReadAlong.wordRanges(chars) {
                for i in word { wordStart[i] = word.lowerBound }
                cuts.insert(word.lowerBound)
                cuts.insert(word.upperBound)
            }
        }
        let shown = lit.flatMap { $0.upperBound <= chars.count ? $0 : nil }
        if let shown {
            cuts.insert(shown.lowerBound)
            cuts.insert(shown.upperBound)
        }
        let edges = cuts.sorted()
        var out = AttributedString()
        for (lo, hi) in zip(edges, edges.dropFirst()) where lo < hi {
            var piece = AttributedString(String(chars[lo..<hi]))
            if tappable, let start = wordStart[lo] { piece.link = URL(string: "\(scheme):\(block)-\(start)") }
            if let shown, shown.contains(lo) { piece.backgroundColor = litColor }
            out.append(piece)
        }
        return out
    }

    static func spot(_ url: URL) -> ReadAlong.Spot? {
        guard url.scheme == scheme else { return nil }
        let parts = url.absoluteString.dropFirst(scheme.count + 1).split(separator: "-")
        guard parts.count == 2, let block = Int(parts[0]), let offset = Int(parts[1]) else { return nil }
        return ReadAlong.Spot(block: block, offset: offset)
    }
}

/// The page on her call screen while she reads: the paragraph she's on and the next, the sentence
/// lit, and any word tapped moves her there. Hide text puts her photo back in full view.
struct ReadAlongCard: View {
    @AppStorage("readingShowText") private var showText = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let reading = ReadAloudCenter.shared
        VStack(spacing: 8) {
            Button(showText ? "Hide text" : "Show text", systemImage: showText ? "text.badge.minus" : "text.alignleft") {
                withAnimation(.easeInOut(duration: 0.25)) { showText.toggle() }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.white.opacity(0.14), in: Capsule())
            .buttonStyle(.plain)
            if showText, let here = reading.currentBlock {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(window(around: here, in: reading.blocks), id: \.0) { index, text in
                                ReadAlongParagraph(index: index, text: text, size: 18, color: .white.opacity(0.92))
                                    .id(index)
                            }
                        }
                        .padding(18)
                    }
                    .frame(maxHeight: 260)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .padding(.horizontal, 14)
                    .onChange(of: here) { withAnimation(Motion.scroll(.easeInOut(duration: 0.3), reduce: reduceMotion)) { proxy.scrollTo(here, anchor: .top) } }
                    .onChange(of: reading.lit) {
                        // Keep the lit sentence in view inside a long paragraph.
                        guard let lit = reading.lit, lit.block == here else { return }
                        let length = max(1, paragraphLength(here, in: reading.blocks))
                        if Double(lit.range.lowerBound) / Double(length) > 0.5 {
                            withAnimation(Motion.scroll(.easeInOut(duration: 0.3), reduce: reduceMotion)) { proxy.scrollTo(here, anchor: .center) }
                        }
                    }
                }
                .transition(.opacity)
            }
        }
    }

    /// The paragraph being read and the two after it.
    private func window(around block: Int, in blocks: [StoryLayout.Block]) -> [(Int, String)] {
        var out: [(Int, String)] = []
        var i = max(0, block)
        while i < blocks.count, out.count < 3 {
            if case .paragraph(let text) = blocks[i] { out.append((i, text)) }
            i += 1
        }
        return out
    }

    private func paragraphLength(_ block: Int, in blocks: [StoryLayout.Block]) -> Int {
        guard blocks.indices.contains(block), case .paragraph(let text) = blocks[block] else { return 0 }
        return text.count
    }
}
