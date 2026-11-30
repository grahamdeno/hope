import SwiftUI
import HopeCore

struct MessageBubble: View {
    let text: String
    let role: ChatRole
    var isStreaming = false

    var body: some View {
        HStack {
            if role == .user { Spacer(minLength: 48) }
            Group {
                if text.isEmpty && isStreaming {
                    ProgressView().controlSize(.small)
                } else {
                    Text(text)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(role == .user ? Color.pink.opacity(0.85) : Color(white: 0.17), in: .rect(cornerRadius: 18))
            .foregroundStyle(.white)
            if role != .user { Spacer(minLength: 48) }
        }
    }
}
