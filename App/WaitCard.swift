import SwiftUI
import HopeCore

/// The one way Hope shows a wait (design review R1): what is happening, a bar only when the progress
/// is real, how long, and what he can do meanwhile. It redraws only when its values change; nothing in
/// it animates on its own, so a long model load costs no drawing.
struct WaitCard: View {
    let title: String
    var symbol: String?
    var symbolTint: Color = ChatColors.accentTint
    /// 0...1 when there is real progress to show; nil draws no bar.
    var fraction: Double?
    /// The quieter second line: time left or time so far.
    var detail: String?
    /// The quietest line: what he can do meanwhile, or the technical line he asked for.
    var hint: String?
    /// In a list or form row: no bubble behind it, the row's own colours, a full-width bar.
    var plain = false
    /// Something went wrong: the bar and the second line turn red.
    var problem = false
    /// Shows a Stop button beside the title.
    var stop: (() -> Void)?

    var body: some View {
        if plain {
            content.frame(maxWidth: .infinity, alignment: .leading)
        } else {
            content
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .foregroundStyle(.white)
                .background(ChatColors.incoming(.dark).opacity(0.6), in: .rect(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
                .frame(maxWidth: 280, alignment: .leading)
        }
    }

    private var detailStyle: AnyShapeStyle {
        if problem { return AnyShapeStyle(Color.red) }
        return plain ? AnyShapeStyle(HierarchicalShapeStyle.secondary) : AnyShapeStyle(Color.white.opacity(0.7))
    }

    private var hintStyle: AnyShapeStyle {
        plain ? AnyShapeStyle(HierarchicalShapeStyle.tertiary) : AnyShapeStyle(Color.white.opacity(0.5))
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    if let symbol {
                        Image(systemName: symbol)
                            .foregroundStyle(symbolTint)
                            .accessibilityHidden(true)
                    }
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel([title, detail, hint].compactMap { $0 }.joined(separator: ", "))
                if let stop {
                    Spacer(minLength: 8)
                    Button("Stop", action: stop)
                        .font(.footnote)
                        .buttonStyle(.borderless)
                }
            }
            if let fraction {
                ProgressView(value: min(max(fraction, 0), 1))
                    .tint(problem ? Color.red : ChatColors.accentTint)
                    .frame(maxWidth: plain ? .infinity : 180)
                    .accessibilityHidden(true)
            }
            if let detail {
                Text(detail)
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(detailStyle)
                    .accessibilityHidden(true)
            }
            if let hint {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(hintStyle)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// The last row of the chat while she is busy before her words appear. Typing dots for the first few
/// seconds and while she writes; once a wait has a name (waking up, reading the chat, a model being
/// prepared) the wait card takes their place, so dots never stand for a five-minute load.
struct ChatWaitRow: View {
    let stage: (stage: ChatStage, since: Date)?
    let progress: PrefillProgress
    /// What VoiceOver says for the dots.
    let status: String
    /// When the whole wait began, so the clock runs across stages (N3).
    var waitStartedAt: Date? = nil
    /// How long her wake-up usually takes here (N3).
    var typicalLoad: TimeInterval? = nil
    /// While she wakes up: one line from her overnight notes, and up to three things to do that load no
    /// model (N3).
    var overnightLine: String? = nil
    var meanwhile: [WaitAction] = []

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            if let stage, let words = words(stage, at: timeline.date) {
                VStack(alignment: .leading, spacing: 8) {
                    WaitCard(title: words.title, detail: words.detail, hint: words.hint)
                    if stage.stage == .loadingModel {
                        if let overnightLine {
                            Text(overnightLine)
                                .font(.footnote.italic())
                                .foregroundStyle(.white.opacity(0.7))
                                .frame(maxWidth: 280, alignment: .leading)
                        }
                        if !meanwhile.isEmpty {
                            MeanwhileRow(actions: meanwhile)
                        }
                    }
                }
            } else {
                TypingBubble()
                    .accessibilityLabel(status)
            }
        }
    }

    private func words(_ stage: (stage: ChatStage, since: Date), at date: Date) -> ChatWait.Card? {
        let snapshot = progress.snapshot()
        return ChatWait.card(stage.stage, elapsed: date.timeIntervalSince(stage.since),
                             readDone: snapshot?.done, readTotal: snapshot?.total,
                             totalElapsed: waitStartedAt.map { date.timeIntervalSince($0) },
                             typicalLoad: typicalLoad)
    }
}

/// Something to do while she wakes that loads no model (N3).
struct WaitAction: Identifiable {
    let title: String
    let symbol: String
    let action: () -> Void
    var id: String { title }
}

/// "Meanwhile": up to three small buttons under the wait card.
struct MeanwhileRow: View {
    let actions: [WaitAction]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Meanwhile")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.5))
            HStack(spacing: 8) {
                ForEach(actions.prefix(3)) { item in
                    Button(action: item.action) {
                        Label(item.title, systemImage: item.symbol)
                            .font(.footnote)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 44)
                            .background(.white.opacity(0.08), in: .capsule)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
