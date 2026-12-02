import SwiftUI
import UIKit
import HopeCore

/// Settings > Decoy chat: the switch, and setting or changing the secret pattern. The decoy can
/// only be switched on once a pattern is saved, so he can't lock himself out.
struct DecoySettingsView: View {
    @Environment(AppSettings.self) private var settings
    @State private var settingPattern = false
    /// Turn the decoy on once the pattern is saved (he flipped the switch before setting one).
    @State private var enableAfterSetup = false

    var body: some View {
        Form {
            Section {
                Toggle("Open to a decoy chat", isOn: Binding(
                    get: { settings.decoyActive },
                    set: { on in
                        if on && !settings.decoyPatternSet {
                            enableAfterSetup = true
                            settingPattern = true
                        } else {
                            settings.decoyEnabled = on
                        }
                    }
                ))
            } footer: {
                Text("When Hope opens (after Face ID, if that's on) it shows an ordinary-looking chat with harmless replies instead of the real app. Draw your secret pattern on that screen to open Hope. Leaving Hope brings the decoy back next time. It starts the next time you leave Hope.")
            }
            Section {
                Button(settings.decoyPatternSet ? "Change secret pattern" : "Set secret pattern") {
                    enableAfterSetup = false
                    settingPattern = true
                }
                if settings.decoyPatternSet {
                    Button("Remove pattern and turn off decoy", role: .destructive) {
                        settings.decoyEnabled = false
                        DecoyPatternStore.remove()
                        settings.refreshDecoyPattern()
                    }
                }
            } footer: {
                Text("The pattern connects at least 4 of 9 points on an invisible 3 × 3 grid that covers the whole screen. Nothing is drawn on the decoy, so draw it in the same place you set it. It's kept only in this phone's Keychain, as a salted hash.")
            }
            Section {
                EmptyView()
            } footer: {
                Text("Forgot it? In the iPhone Settings app, open Apps > Hope and turn on Reset start screen, then open Hope. After Face ID or your passcode, the decoy is turned off and the pattern removed.")
            }
        }
        .navigationTitle("Decoy chat")
        .fullScreenCover(isPresented: $settingPattern) {
            PatternSetupView { cells in
                if let cells, DecoyPatternStore.save(cells) {
                    settings.refreshDecoyPattern()
                    if enableAfterSetup { settings.decoyEnabled = true }
                }
                enableAfterSetup = false
                settingPattern = false
            }
        }
    }
}

/// Full screen, so the 3 × 3 grid here sits exactly where the invisible one is on the decoy.
/// Draw the pattern, then draw it again to confirm. `onDone(nil)` means cancelled.
struct PatternSetupView: View {
    let onDone: ([Int]?) -> Void

    private enum Step { case first, confirm }
    @State private var step: Step = .first
    @State private var firstCells: [Int] = []
    @State private var stroke: [DecoyPattern.Point] = []
    @State private var message = "Draw a pattern connecting at least 4 dots."

    private var liveCells: [Int] { DecoyPattern.cells(from: stroke) }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack {
                Color(.systemBackground)
                // Lines between the dots touched so far.
                Path { path in
                    let pts = liveCells.map { point(DecoyPattern.center(of: $0), in: size) }
                    if let first = pts.first {
                        path.move(to: first)
                        for p in pts.dropFirst() { path.addLine(to: p) }
                        if let last = stroke.last { path.addLine(to: point(last, in: size)) }
                    }
                }
                .stroke(Color.accentColor.opacity(0.6), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                ForEach(0..<9, id: \.self) { cell in
                    let on = liveCells.contains(cell)
                    Circle()
                        .fill(on ? Color.accentColor : Color.secondary.opacity(0.4))
                        .frame(width: on ? 26 : 18, height: on ? 26 : 18)
                        .position(point(DecoyPattern.center(of: cell), in: size))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        stroke.append(normalized(value.location, in: size))
                    }
                    .onEnded { _ in finishStroke() }
            )
        }
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                Text(step == .first ? "Set secret pattern" : "Draw it again")
                    .font(.headline)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 12)
            .padding(.horizontal, 24)
            .allowsHitTesting(false)
        }
        .overlay(alignment: .bottom) {
            Button("Cancel") { onDone(nil) }
                .padding(.bottom, 12)
        }
    }

    private func finishStroke() {
        let cells = liveCells
        stroke = []
        guard DecoyPattern.isUsable(cells) else {
            if !cells.isEmpty { message = "Connect at least \(DecoyPattern.minimumCells) dots. Try again." }
            return
        }
        switch step {
        case .first:
            firstCells = cells
            step = .confirm
            message = "Draw the same pattern to confirm."
        case .confirm:
            if cells == firstCells {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onDone(cells)
            } else {
                firstCells = []
                step = .first
                message = "That didn't match. Start again."
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
    }

    private func normalized(_ p: CGPoint, in size: CGSize) -> DecoyPattern.Point {
        DecoyPattern.Point(x: Double(p.x / max(size.width, 1)), y: Double(p.y / max(size.height, 1)))
    }

    private func point(_ p: DecoyPattern.Point, in size: CGSize) -> CGPoint {
        CGPoint(x: CGFloat(p.x) * size.width, y: CGFloat(p.y) * size.height)
    }
}
