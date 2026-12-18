import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import HopeCore

/// Shows the decoy journal in its own window above everything in Hope (including any sheet or
/// full-screen viewer that was open), so the real app keeps running underneath but is never on
/// screen. The secret pattern is watched for by a gesture recognizer on that window that never
/// claims a touch: scrolling and tapping in the journal work as usual while it listens.
@MainActor
final class DecoyWindow {
    static let shared = DecoyWindow()
    private var window: UIWindow?
    /// Intruder photo: starts at the first touch on the decoy and fires once per showing after
    /// `IntruderLog.decoySeconds` without the pattern. Stopped when the decoy hides or Hope leaves
    /// the screen, so time away never counts.
    private var intruderTimer: Task<Void, Never>?
    private var resignObserver: NSObjectProtocol?

    var isShowing: Bool { window != nil }

    private func noteTouch() {
        guard intruderTimer == nil, IntruderLog.decoyOn else { return }
        intruderTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(IntruderLog.decoySeconds))
            guard !Task.isCancelled, let self, self.isShowing else { return }
            IntruderLog.shared.capture(.decoy)
        }
    }

    private func stopIntruderTimer() {
        intruderTimer?.cancel()
        intruderTimer = nil
    }

    func show(onPattern: @escaping () -> Void) {
        guard window == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        // Put away the real app's keyboard so it doesn't come up over the decoy.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let host = UIHostingController(rootView: DecoyJournalView())
        host.view.backgroundColor = .systemGroupedBackground
        host.view.accessibilityViewIsModal = true
        let w = UIWindow(windowScene: scene)
        w.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.normal.rawValue + 1)
        w.rootViewController = host
        let recognizer = SecretPatternRecognizer(onTouch: { [weak self] in
            self?.noteTouch()
        }, onStroke: { stroke in
            // While the start-up gate is armed only a Z gets in; after that, only his saved pattern.
            if DecoyStartGate.isArmed {
                if DecoyZ.matches(stroke) { onPattern() }
                return
            }
            let cells = DecoyPattern.cells(from: stroke)
            if DecoyPattern.isUsable(cells), DecoyPatternStore.matches(cells) { onPattern() }
        })
        w.addGestureRecognizer(recognizer)
        w.makeKeyAndVisible()
        window = w
        resignObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopIntruderTimer() }
        }
    }

    func hide() {
        stopIntruderTimer()
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        guard let w = window else { return }
        w.endEditing(true)
        w.isHidden = true
        let scene = w.windowScene
        window = nil
        scene?.windows.first { $0 !== w && $0.windowLevel == .normal && !$0.isHidden }?.makeKey()
    }
}

/// Watches one-finger strokes anywhere on the decoy window and reports each finished stroke's
/// points (0...1 of the window). It never begins, so it never takes a touch away from the decoy's own
/// controls; it only listens.
private final class SecretPatternRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let onTouch: () -> Void
    private let onStroke: ([DecoyPattern.Point]) -> Void
    private var points: [DecoyPattern.Point] = []
    private var tracking = false

    init(onTouch: @escaping () -> Void, onStroke: @escaping ([DecoyPattern.Point]) -> Void) {
        self.onTouch = onTouch
        self.onStroke = onStroke
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    private func normalized(_ touch: UITouch) -> DecoyPattern.Point? {
        guard let view, view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        let loc = touch.location(in: view)
        return DecoyPattern.Point(x: Double(loc.x / view.bounds.width), y: Double(loc.y / view.bounds.height))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        onTouch()
        let active = event.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled }.count ?? touches.count
        if tracking || active > 1 || touches.count > 1 {
            // A second finger: not a pattern.
            tracking = false
            points = []
            state = .failed
            return
        }
        tracking = true
        points = touches.first.flatMap(normalized).map { [$0] } ?? []
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracking, let touch = touches.first else { return }
        for t in event.coalescedTouches(for: touch) ?? [touch] {
            if let p = normalized(t) { points.append(p) }
        }
        if points.count > 4000 { points.removeFirst(points.count - 4000) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if tracking, let p = touches.first.flatMap(normalized) { points.append(p) }
        finish(evaluate: tracking)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        // A scroll in the decoy cancels touches to its views; the stroke so far still counts.
        finish(evaluate: tracking)
    }

    private func finish(evaluate: Bool) {
        let stroke = points
        tracking = false
        points = []
        state = .failed
        guard evaluate, !stroke.isEmpty else { return }
        onStroke(stroke)
    }

    override func reset() {
        super.reset()
        tracking = false
        points = []
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// The decoy: a plain journal. It never uses the chat model, her persona, or anything stored in
/// Hope. Notes he adds or edits are kept in their own file. Nothing on screen hints at another mode.
struct DecoyJournalView: View {
    @State private var saved = DecoyJournal.Saved.empty
    @State private var opened: UUID?
    @State private var composing = false
    @State private var covered = UIApplication.shared.applicationState != .active
    /// Ignore the first assignment from disk so opening the journal does not rewrite the file.
    @State private var loaded = false

    private var entries: [DecoyEntry] { DecoyJournal.entries(saved: saved, on: .now) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(entries) { entry in
                        Button { opened = entry.id } label: {
                            DecoyEntryCard(entry: entry)
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            if DecoyJournal.canDelete(entry) {
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    if let next = DecoyJournal.deleting(id: entry.id, from: saved) { saved = next }
                                }
                            }
                        }
                        .accessibilityHint("Opens the entry")
                    }
                } header: {
                    Text(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Journal")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(item: $opened) { id in
                DecoyEntryScreen(id: id, saved: $saved)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button { composing = true } label: {
                    Label("New entry", systemImage: "square.and.pencil")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 8)
                .background(.bar)
                .accessibilityHint("Writes a new journal entry")
            }
        }
        .background(Color(.systemGroupedBackground))
        .sheet(isPresented: $composing) {
            DecoyNewEntrySheet { title, body in
                if let next = DecoyJournal.adding(title: title, body: body, on: .now, to: saved) {
                    saved = next
                }
            }
        }
        .onChange(of: saved) { _, new in if loaded { DecoyJournalDisk.store(new) } }
        .task {
            saved = DecoyJournalDisk.load()
            loaded = true
        }
        .overlay {
            // Same cover as the real app in the app switcher.
            if covered { PrivacyCover() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in covered = true }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in covered = false }
    }
}

private struct DecoyEntryCard: View {
    let entry: DecoyEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(entry.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Circle()
                    .fill(Self.color(entry.mood))
                    .frame(width: 8, height: 8)
                    .accessibilityLabel(entry.mood.label)
            }
            Text(entry.title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
            Text(DecoyJournal.preview(entry.body))
                .font(.body)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if entry.edited {
                Text("Edited")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private static func color(_ mood: DecoyEntry.Mood) -> Color {
        switch mood {
        case .calm: return .teal
        case .fine: return .green
        case .good: return .orange
        case .tired: return .indigo
        }
    }
}

/// Read one page, or change its title and body. The date stays. Done writes the decoy store.
private struct DecoyEntryScreen: View {
    let id: UUID
    @Binding var saved: DecoyJournal.Saved
    @State private var editing = false
    @State private var titleDraft = ""
    @State private var bodyDraft = ""

    private var entry: DecoyEntry? {
        DecoyJournal.entries(saved: saved, on: .now).first { $0.id == id }
    }

    var body: some View {
        ScrollView {
            if let entry {
                VStack(alignment: .leading, spacing: 16) {
                    Text(entry.date.formatted(.dateTime.weekday(.wide).month(.wide).day().year()))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if editing {
                        TextField("Title", text: $titleDraft, axis: .vertical)
                            .font(.title.weight(.semibold))
                        TextField("Write a few lines", text: $bodyDraft, axis: .vertical)
                            .font(.body)
                            .lineLimit(6...40)
                    } else {
                        Text(entry.title)
                            .font(.title.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if entry.edited {
                            Text("Edited")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Text(entry.body)
                            .font(.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(20)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .navigationTitle(editing ? "Edit" : "Entry")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(editing ? "Done" : "Edit") {
                    if editing { finishEditing() } else { beginEditing() }
                }
            }
        }
        .onAppear { if !editing { loadDraft() } }
    }

    private func loadDraft() {
        titleDraft = entry?.title ?? ""
        bodyDraft = entry?.body ?? ""
    }

    private func beginEditing() {
        loadDraft()
        editing = true
    }

    private func finishEditing() {
        guard let entry else { editing = false; return }
        guard let text = DecoyJournal.cleaned(title: titleDraft, body: bodyDraft) else {
            loadDraft()
            editing = false
            return
        }
        if text.title != entry.title || text.body != entry.body,
           let next = DecoyJournal.updating(id: entry.id, title: text.title, body: text.body, in: saved, on: .now) {
            saved = next
        }
        editing = false
    }
}

private struct DecoyNewEntrySheet: View {
    let onSave: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var bodyText = ""

    private var canSave: Bool { DecoyJournal.cleaned(title: title, body: bodyText) != nil }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $title)
                TextField("Write a few lines", text: $bodyText, axis: .vertical)
                    .lineLimit(8...24)
            }
            .navigationTitle("New entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(title, bodyText)
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
        }
        .presentationDragIndicator(.visible)
    }
}
