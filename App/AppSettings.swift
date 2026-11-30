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

    init() {
        let defaults = UserDefaults.standard
        temperature = defaults.object(forKey: "temperature") as? Double ?? Double(LoadSettings.defaultTemperature)
        faceIDLock = defaults.bool(forKey: "faceIDLock")
    }
}
