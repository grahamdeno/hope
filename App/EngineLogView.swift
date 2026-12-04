import SwiftUI
import UIKit

/// Settings > Models > Advanced > Picture engine log.
struct EngineLogView: View {
    @State private var lines = EngineLog.lines
    @State private var copied = false

    var body: some View {
        List {
            Section {
                Button(copied ? "Copied" : "Copy the log") {
                    UIPasteboard.general.string = lines.joined(separator: "\n")
                    copied = true
                }
                Button("Clear the log", role: .destructive) {
                    EngineLog.clear()
                    lines = []
                }
            } footer: {
                Text("What the picture model did, newest first: loads, draws, waits, stops and Release. No prompts or messages are in it. If a picture gets stuck, copy this and paste it to Claude.")
            }
            Section {
                if lines.isEmpty { Text("Nothing yet.").foregroundStyle(.secondary) }
                ForEach(Array(lines.reversed().enumerated()), id: \.offset) { _, line in
                    Text(line).font(.caption.monospaced())
                }
            }
        }
        .navigationTitle("Picture engine log")
        .refreshable { lines = EngineLog.lines }
        .onAppear { lines = EngineLog.lines }
    }
}

/// The picture model's own row on the Jobs screen: shown whenever the model is busy, including a
/// stopped load that is still finishing (a load can't be stopped part-way), which is not a job.
struct PictureModelRow: View {
    let activity: EngineActivity

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            if let line = activity.statusLine(now: context.date) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Photo model", systemImage: "cpu")
                        .font(.subheadline.weight(.semibold))
                    Text(line).font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Text("The photo model is free.").foregroundStyle(.secondary)
            }
        }
    }
}
