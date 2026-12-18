import SwiftUI
import HopeCore

/// One error look everywhere (design review 2, N5): her plain sentence, and the system's words only
/// behind Details. Text without a detail shows as the plain line alone.
struct ErrorLine: View {
    enum Tone { case problem, secondary }

    let text: String
    var tone: Tone = .problem
    @State private var showDetail = false

    var body: some View {
        let parts = ErrorText.split(text)
        VStack(alignment: .leading, spacing: 4) {
            Text(parts.plain)
                .font(.footnote)
                .foregroundStyle(tone == .problem ? Color.orange : Color.secondary)
            if let detail = parts.detail {
                Button(showDetail ? "Hide details" : "Details") { showDetail.toggle() }
                    .font(.caption)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .frame(minHeight: 28)
                if showDetail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
