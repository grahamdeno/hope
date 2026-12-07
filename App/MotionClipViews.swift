import SwiftUI
import HopeCore

/// "Make a moving clip" on a photo in the chat: what she does, in his words, and a rough time.
/// Her photo model draws a few keyframes of that movement from the photo; they play forward and back
/// with in-between frames (`MotionClip`). The pose stays on this phone only.
struct MotionClipSheet: View {
    var warm: Bool
    var onMake: (String) -> Void
    var onCancel: () -> Void

    @State private var pose = ""
    @FocusState private var typing: Bool

    private var minutes: ClosedRange<Int> { MotionClip.estimateMinutes(warm: warm) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What she does, step by step", text: $pose, axis: .vertical)
                        .lineLimit(2...5)
                        .focused($typing)
                } footer: {
                    Text("Separate the steps with commas or \"then\". Leave it empty for small, natural movements.")
                }
                Section {
                    LabeledContent("Length", value: String(format: "%.0f-second loop", MotionClip.seconds()))
                    LabeledContent("Time", value: "about \(minutes.lowerBound) to \(minutes.upperBound) min")
                } footer: {
                    Text(warm
                         ? "Her photo model draws \(MotionClip.drawnKeyframes) keyframes, then the phone fills in the frames between them. Every keyframe is checked as an adult first. Best on the charger, or tonight in Night mode."
                         : "Includes her photo model's warm-up. Her photo model draws \(MotionClip.drawnKeyframes) keyframes, then the phone fills in the frames between them. Every keyframe is checked as an adult first. Best on the charger, or tonight in Night mode.")
                }
            }
            .navigationTitle("Moving clip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Make it") { onMake(pose.trimmingCharacters(in: .whitespacesAndNewlines)) }
                        .accessibilityHint("Starts the clip; it shows up in the chat when it's done.")
                }
            }
            .onAppear { typing = true }
        }
        .presentationDetents([.medium, .large])
    }
}
