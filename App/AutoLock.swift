import AVFoundation
import CoreMotion
import SwiftUI
import UIKit
import Observation

/// Auto-lock (his request, Settings > Between us): Hope drops back behind its lock (Face ID, then the
/// decoy journal) when it's been left alone, or when the phone is put face down. Leaving Hope already
/// locks it (`RootView`, on background).
///
/// - Idle: no touch and no typing for 1, 2 or 5 minutes (default 2; or off). If her voice, a reading or a
///   video with sound is playing then, a 10-second warning with Stay open comes first.
/// - Face down: the phone lying screen-down for about a second locks at once (motion only; no
///   permission, and the proximity sensor is never turned on).
/// - Nothing happens while neither Face ID lock nor the decoy is on, since there'd be nothing to lock to.
@MainActor
@Observable
final class AutoLock {
    static let shared = AutoLock()

    static let minutesKey = "autoLockMinutes"
    static let faceDownKey = "autoLockFaceDown"
    static let minuteChoices = [0, 1, 2, 5]
    static let warningSeconds: Double = 10

    /// When the warning's countdown ends; nil while no warning is showing.
    private(set) var warningUntil: Date?

    /// Set by `RootView`: puts Hope back behind its lock.
    @ObservationIgnored var onLock: (() -> Void)?

    @ObservationIgnored private var armed = false
    @ObservationIgnored private var lastActivity = Date()
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private var faceDownSince: Date?
    @ObservationIgnored private var textObservers: [NSObjectProtocol] = []

    static var minutes: Int {
        let stored = UserDefaults.standard.object(forKey: minutesKey) as? Int ?? 2
        return minuteChoices.contains(stored) ? stored : 2
    }
    static var faceDownOn: Bool { UserDefaults.standard.object(forKey: faceDownKey) as? Bool ?? true }

    private init() {
        // Typing (the keyboard has its own window, so its taps never reach the touch watcher) and
        // dictation both change text.
        for name in [UITextField.textDidChangeNotification, UITextView.textDidChangeNotification] {
            textObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AutoLock.shared.touched() }
            })
        }
    }

    /// Armed only while the real app is on screen and some lock is on.
    func setArmed(_ on: Bool) {
        guard on != armed else { return }
        armed = on
        warningUntil = nil
        lastActivity = Date()
        ticker?.cancel()
        ticker = nil
        stopMotion()
        guard on else { return }
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.tick()
            }
        }
        startMotion()
    }

    /// Any touch or typing on the real app.
    func touched() {
        lastActivity = Date()
        if warningUntil != nil { warningUntil = nil }
    }

    /// The warning's Stay open button: the clock starts again.
    func stayOpen() { touched() }

    /// Starts or stops face-down watching after the switch changes.
    func settingsChanged() {
        guard armed else { return }
        stopMotion()
        startMotion()
        lastActivity = Date()
        warningUntil = nil
    }

    private func tick() {
        guard armed else { return }
        let minutes = Self.minutes
        guard minutes > 0 else {
            warningUntil = nil
            return
        }
        let now = Date()
        if let until = warningUntil {
            if now >= until { lock() }
            return
        }
        guard now.timeIntervalSince(lastActivity) >= Double(minutes) * 60 else { return }
        if MediaHold.shared.anyPlaying {
            warningUntil = now.addingTimeInterval(Self.warningSeconds)
        } else {
            lock()
        }
    }

    private func lock() {
        warningUntil = nil
        guard armed else { return }
        EngineLog.add("auto-lock: Hope locked")
        onLock?()
    }

    // MARK: Face down

    private func startMotion() {
        guard Self.faceDownOn, motion.isDeviceMotionAvailable else { return }
        faceDownSince = nil
        motion.deviceMotionUpdateInterval = 1.0 // face down only needs a slow check; 5 Hz kept the sensors busy
        motion.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
            guard let data else { return }
            MainActor.assumeIsolated { self?.motionUpdate(gravityZ: data.gravity.z) }
        }
    }

    private func stopMotion() {
        if motion.isDeviceMotionActive { motion.stopDeviceMotionUpdates() }
        faceDownSince = nil
    }

    /// Gravity z is about +1 with the screen facing the floor.
    private func motionUpdate(gravityZ: Double) {
        guard armed else { return }
        guard gravityZ > 0.85 else {
            faceDownSince = nil
            return
        }
        let now = Date()
        if let since = faceDownSince {
            if now.timeIntervalSince(since) >= 1.0 {
                faceDownSince = nil
                lock()
            }
        } else {
            faceDownSince = now
        }
    }
}

/// Hope's own sounds (reading aloud, her voice on a message, a call, Found videos with sound) at lock
/// time. On headphones or in the car they keep going. On the phone's speaker (or any other speaker)
/// they pause at lock and pick up from the same spot once Hope is unlocked. Unplugging headphones
/// pauses them too; on the unlocked app a Resume pill brings them back.
@MainActor
@Observable
final class MediaHold {
    static let shared = MediaHold()

    /// Something Hope paused that it will (or can) resume.
    private(set) var held = false
    /// The real app is on screen (resume right away instead of waiting for an unlock).
    @ObservationIgnored var appVisible = false

    /// Resume on its own at the next unlock (paused by a lock, not on the open app).
    @ObservationIgnored private var resumeAtUnlock = false
    @ObservationIgnored private var heldRead = false
    @ObservationIgnored private var heldVoice = false
    @ObservationIgnored private var heldCall = false
    @ObservationIgnored private var heldPlayers: [AVPlayer] = []
    @ObservationIgnored private let players = NSHashTable<AVPlayer>.weakObjects()
    @ObservationIgnored private var routeObserver: NSObjectProtocol?

    private init() {
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            guard raw.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:)) == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated {
                // Behind the lock it picks up again at the unlock; on the open app, from the Resume pill.
                MediaHold.shared.pauseAll(untilUnlock: !MediaHold.shared.appVisible)
            }
        }
    }

    /// A video player with sound to look after (Found viewer).
    func track(_ player: AVPlayer) {
        players.add(player)
        watchSpeech()
        if speechMuting, !player.isMuted {
            player.isMuted = true
            speechMuted.add(player)
        }
    }

    // MARK: Her voice over videos (his request)

    /// She's reading, saying a message or on a call: videos play without sound until she stops. Only
    /// the player is muted for that time; a video's saved mute (`FoundItem.muted`) is never changed.
    @ObservationIgnored private(set) var speechMuting = false
    @ObservationIgnored private let speechMuted = NSHashTable<AVPlayer>.weakObjects()
    @ObservationIgnored private var watchingSpeech = false

    private var speechPlaying: Bool {
        ReadAloudCenter.shared.isPlaying || VoiceCenter.shared.isSounding || CallCenter.shared.isSounding
    }

    /// Follows her voice starting and stopping (Observation), muting or restoring the videos.
    func watchSpeech() {
        guard !watchingSpeech else { return }
        watchingSpeech = true
        observeSpeech()
    }

    private func observeSpeech() {
        applySpeech(withObservationTracking { speechPlaying } onChange: {
            Task { @MainActor in MediaHold.shared.observeSpeech() }
        })
    }

    private func applySpeech(_ speaking: Bool) {
        guard speaking != speechMuting else { return }
        speechMuting = speaking
        if speaking {
            for player in players.allObjects where !player.isMuted {
                player.isMuted = true
                speechMuted.add(player)
            }
        } else {
            for player in speechMuted.allObjects { player.isMuted = false }
            speechMuted.removeAllObjects()
        }
    }

    var anyPlaying: Bool {
        ReadAloudCenter.shared.isPlaying || VoiceCenter.shared.isSounding || CallCenter.shared.isSounding
            || players.allObjects.contains { $0.rate > 0 && !$0.isMuted }
    }

    /// Headphones, Bluetooth or the car: private enough to keep playing behind the lock.
    static var privateRoute: Bool {
        let privatePorts: Set<AVAudioSession.Port> = [.headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .carAudio]
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        return !outputs.isEmpty && outputs.allSatisfy { privatePorts.contains($0.portType) }
    }

    /// Hope just locked (auto-lock, face down, or leaving the app).
    func locked() {
        guard !Self.privateRoute else { return }
        pauseAll(untilUnlock: true)
    }

    /// The real app is back on screen after an unlock.
    func unlocked() {
        guard held, resumeAtUnlock else { return }
        resume()
    }

    func pauseAll(untilUnlock: Bool) {
        if untilUnlock { resumeAtUnlock = true }
        if ReadAloudCenter.shared.isPlaying {
            ReadAloudCenter.shared.pause()
            heldRead = true
        }
        if VoiceCenter.shared.isSounding, VoiceCenter.shared.holdForLock() { heldVoice = true }
        if CallCenter.shared.isSounding, CallCenter.shared.holdForLock() { heldCall = true }
        for player in players.allObjects where player.rate > 0 && !player.isMuted {
            player.pause()
            heldPlayers.append(player)
        }
        held = heldRead || heldVoice || heldCall || !heldPlayers.isEmpty
        if !held { resumeAtUnlock = false }
    }

    func resume() {
        if heldRead { ReadAloudCenter.shared.resume() }
        if heldVoice { VoiceCenter.shared.releaseHold() }
        if heldCall { CallCenter.shared.releaseHold() }
        for player in heldPlayers { player.play() }
        heldRead = false
        heldVoice = false
        heldCall = false
        heldPlayers = []
        held = false
        resumeAtUnlock = false
    }
}

// MARK: Touch watching

/// Sees every touch on the app's window without ever taking one (like the decoy's pattern watcher).
private final class ActivityRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let onTouch: () -> Void

    init(onTouch: @escaping () -> Void) {
        self.onTouch = onTouch
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        onTouch()
        state = .failed
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// Put once in the app's view tree; adds the touch watcher to its window.
struct AutoLockTouchWatcher: UIViewRepresentable {
    func makeUIView(context: Context) -> WatcherView { WatcherView() }
    func updateUIView(_ uiView: WatcherView, context: Context) {}

    final class WatcherView: UIView {
        private weak var watchedWindow: UIWindow?
        private var recognizer: ActivityRecognizer?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let window, window !== watchedWindow else { return }
            if let recognizer { watchedWindow?.removeGestureRecognizer(recognizer) }
            let r = ActivityRecognizer { AutoLock.shared.touched() }
            window.addGestureRecognizer(r)
            recognizer = r
            watchedWindow = window
        }
    }
}

// MARK: Views

/// The 10-second warning, and the Resume pill after headphones were unplugged.
struct AutoLockOverlay: View {
    @State private var autoLock = AutoLock.shared
    @State private var hold = MediaHold.shared

    var body: some View {
        VStack {
            Spacer()
            if let until = autoLock.warningUntil {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let left = max(0, Int(until.timeIntervalSince(context.date).rounded(.up)))
                    HStack(spacing: 12) {
                        Image(systemName: "lock.fill").foregroundStyle(.secondary)
                        Text("Hope locks in \(left) s")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                        Spacer(minLength: 0)
                        Button("Stay open") { autoLock.stayOpen() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 12)
                }
            } else if hold.held {
                HStack(spacing: 12) {
                    Image(systemName: "pause.fill").foregroundStyle(.secondary)
                    Text("Audio paused").font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    Button("Resume") { hold.resume() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                .padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 12)
            }
        }
        .padding(.bottom, 90)
        .allowsHitTesting(autoLock.warningUntil != nil || hold.held)
    }
}

/// Settings > Between us > Auto-lock.
struct AutoLockSection: View {
    @Environment(AppSettings.self) private var settings
    @AppStorage(AutoLock.minutesKey) private var minutes = 2
    @AppStorage(AutoLock.faceDownKey) private var faceDown = true

    var body: some View {
        Section {
            Picker("Lock when left alone", selection: $minutes) {
                Text("Off").tag(0)
                Text("1 minute").tag(1)
                Text("2 minutes").tag(2)
                Text("5 minutes").tag(5)
            }
            Toggle("Lock when face down", isOn: $faceDown)
                .onChange(of: faceDown) { AutoLock.shared.settingsChanged() }
        } header: {
            Text("Auto-lock")
        } footer: {
            if settings.faceIDLock || settings.decoyActive {
                Text("Hope goes back behind Face ID and the decoy journal when nothing on the screen has been touched for that long, when the phone is put face down, and whenever you leave Hope. If her voice, a reading or a video is playing, a 10-second warning with Stay open comes first. After it locks, audio keeps going on headphones or in the car; on the phone's speaker it pauses and picks up where it left off when you unlock.")
            } else {
                Text("Turn on Face ID lock or the decoy journal first. Auto-lock needs something to lock to.")
            }
        }
    }
}
