import Foundation
import Observation
import HopeCore

@Observable
final class AppSettings {
    var temperature: Double {
        didSet { UserDefaults.standard.set(temperature, forKey: "temperature") }
    }
    var faceIDLock: Bool {
        didSet { UserDefaults.standard.set(faceIDLock, forKey: "faceIDLock") }
    }
    /// Open to the decoy journal (after Face ID, when that's on); the real app opens only after the
    /// secret pattern. Only takes effect while a pattern is saved (`decoyPatternSet`).
    var decoyEnabled: Bool {
        didSet { UserDefaults.standard.set(decoyEnabled, forKey: "decoyEnabled") }
    }
    /// Whether a secret pattern is in the Keychain. Cached here so views don't hit the Keychain on
    /// every redraw; refresh with `refreshDecoyPattern()` after saving or removing it.
    var decoyPatternSet: Bool

    /// The start-up gate (his request): until a Z has been drawn once, Hope opens to the decoy and
    /// only a Z gets in. Drawing it ends the gate for good, turns the decoy off and removes any saved
    /// pattern. It is only ever written when the Z is drawn, never at launch, so a locked start (when
    /// the settings file can't be read and `LaunchGuard` opens nothing) can't change it.
    var startGateArmed: Bool

    /// The decoy is shown while the start-up gate is armed, or when it's on and a pattern exists, so
    /// a missing pattern (a new phone, a wiped Keychain) can never lock him out.
    var decoyActive: Bool { startGateArmed || (decoyEnabled && decoyPatternSet) }

    /// The Z was drawn (or the start screen was reset): the gate ends for good, and the decoy and its
    /// pattern are cleared, so the next open goes straight to her.
    func finishStartGate() {
        DecoyStartGate.markDone()
        startGateArmed = false
        decoyEnabled = false
        DecoyPatternStore.remove()
        refreshDecoyPattern()
    }

    func refreshDecoyPattern() {
        decoyPatternSet = DecoyPatternStore.isSet
    }

    init() {
        let defaults = UserDefaults.standard
        temperature = defaults.object(forKey: "temperature") as? Double ?? Double(LoadSettings.defaultTemperature)
        faceIDLock = defaults.bool(forKey: "faceIDLock")
        decoyEnabled = defaults.bool(forKey: "decoyEnabled")
        decoyPatternSet = DecoyPatternStore.isSet
        startGateArmed = DecoyStartGate.isArmed
    }
}
