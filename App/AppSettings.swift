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

    /// The decoy is shown only when it's on and a pattern exists, so a missing pattern (a new
    /// phone, a wiped Keychain) can never lock him out.
    var decoyActive: Bool { decoyEnabled && decoyPatternSet }

    func refreshDecoyPattern() {
        decoyPatternSet = DecoyPatternStore.isSet
    }

    init() {
        let defaults = UserDefaults.standard
        temperature = defaults.object(forKey: "temperature") as? Double ?? Double(LoadSettings.defaultTemperature)
        faceIDLock = defaults.bool(forKey: "faceIDLock")
        decoyEnabled = defaults.bool(forKey: "decoyEnabled")
        decoyPatternSet = DecoyPatternStore.isSet
    }
}
