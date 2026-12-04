import SwiftUI
import SwiftData
import HopeCore

/// Every queued or running job (t138u): drag to set what runs next (the running job stays on top),
/// swipe to cancel or pause, and a history of finished, failed and cancelled jobs with Retry.
/// Her chat replies always come first and aren't listed.
struct JobsView: View {
    @Environment(ChatController.self) private var chat
    private var jobs: JobCenter { JobCenter.shared }
    @State private var note: String?
    @Environment(ModelStore.self) private var modelStore
    @State private var releaseNote: String?
    @State private var releasing = false

    var body: some View {
        List {
            // Night mode (t269u): jobs only run with Hope open, so overnight work runs with it open on the charger.
            NightModeStartSection(showsFooter: true)
            // The model itself, which isn't a job: a stopped load keeps it busy until the load ends.
            Section {
                PictureModelRow(activity: ImageEngine.shared.activity)
            } footer: {
                Text("A model load can't be stopped part-way. When a picture is stopped during one, the photo model stays busy here until the load ends, and Try again on that photo picks the load up instead of starting over.")
            }
            Section {
                if jobs.board.queue.isEmpty {
                    Text("Nothing is waiting or running.").foregroundStyle(.secondary)
                }
                ForEach(jobs.board.queue) { entry in
                    JobRow(entry: entry, live: entry.status == .running ? chat.pictureStatus : nil)
                        .moveDisabled(entry.status == .running)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button("Cancel", role: .destructive) { jobs.cancel(entry.id) }
                        }
                        .swipeActions(edge: .leading) {
                            if entry.status == .paused {
                                Button("Resume") { jobs.resume(entry.id) }.tint(.green)
                            } else {
                                Button("Pause") { jobs.pause(entry.id) }.tint(.orange)
                            }
                        }
                        .contextMenu {
                            if entry.status == .paused {
                                Button("Resume", systemImage: "play") { jobs.resume(entry.id) }
                            } else {
                                Button("Pause", systemImage: "pause") { jobs.pause(entry.id) }
                            }
                            Button("Cancel", systemImage: "xmark", role: .destructive) { jobs.cancel(entry.id) }
                        }
                }
                .onMove { from, to in
                    var ids = jobs.board.queue.map(\.id)
                    ids.move(fromOffsets: from, toOffset: to)
                    jobs.reorder(ids)
                }
            } header: {
                Text("Running and waiting")
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Drag to change what runs next; the running job stays on top. Swipe left to cancel, right to pause or resume. Pausing takes effect before its next step. Her replies to you always come first.")
                    if !jobs.board.queue.isEmpty {
                        Button("Clear stuck jobs", role: .destructive) {
                            jobs.clearStuck(keeping: chat.currentLivePhoto)
                        }
                            .font(.footnote.weight(.semibold))
                    }
                    // Frees the picture model. The picture he is making is left running.
                    Button(releasing ? "Releasing the picture model…" : "Release picture model", role: .destructive) {
                        releasing = true
                        releaseNote = nil
                        Task {
                            releaseNote = await chat.releasePictureModelNow(modelStore: modelStore)
                            releasing = false
                        }
                    }
                    .font(.footnote.weight(.semibold))
                    .disabled(releasing)
                    if let releaseNote { Text(releaseNote).font(.footnote) }
                }
            }
            Section {
                if jobs.board.history.isEmpty {
                    Text("No finished jobs yet.").foregroundStyle(.secondary)
                }
                ForEach(jobs.board.history) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        JobRow(entry: entry, live: nil)
                        if entry.status != .done, jobs.canRetry(entry) {
                            Button("Retry", systemImage: "arrow.clockwise") {
                                note = jobs.retryJob(entry) ? nil : "Open it where you made it to try again."
                            }
                            .font(.footnote)
                            .buttonStyle(.bordered)
                        }
                    }
                }
                if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
            } header: {
                HStack {
                    Text("History")
                    Spacer()
                    if !jobs.board.history.isEmpty { Button("Clear") { jobs.clearHistory() }.font(.caption) }
                }
            }
        }
        .navigationTitle("Jobs")
        .toolbar { EditButton() }
    }
}

struct JobRow: View {
    let entry: JobBoard.Entry
    let live: String?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: entry.kind.symbol).foregroundStyle(.pink).frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    Text(entry.kind.label)
                    Text("·")
                    Text(entry.status == .queued && entry.waiting ? "Waiting for its turn" : entry.status.label)
                        .foregroundStyle(color)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if !entry.status.isFinished, let progress = entry.progress {
                    ProgressView(value: progress).tint(.pink)
                }
                if let line = live ?? entry.detail, !entry.status.isFinished {
                    Text(line).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
                if let reason = entry.reason, entry.status.isFinished {
                    Text(reason).font(.caption2).foregroundStyle(entry.status == .failed ? .red : .secondary).lineLimit(3)
                }
                Text(timeLine).font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }

    private var color: Color {
        switch entry.status {
        case .running: .pink
        case .paused: .orange
        case .failed: .red
        default: .secondary
        }
    }

    private var timeLine: String {
        let style = Date.RelativeFormatStyle(presentation: .named)
        if let ended = entry.endedAt { return "Ended " + ended.formatted(style) }
        if let started = entry.startedAt { return "Started " + started.formatted(style) }
        return "Added " + entry.createdAt.formatted(style)
    }
}
