import Foundation

/// How a newer model reaches the phone without heating it more than it has to.
///
/// Downloading is network work and stays light. Preparing (compiling the Core ML packages for this
/// phone) is the heavy step, so while a working photo model is already on the phone it runs only
/// when the phone is charging and its temperature reads normal, unless he taps Prepare now. Nothing
/// here loads a model: the next real photo does the one warm-up it would need anyway.
public enum ModelUpdates {
    /// UserDefaults key for `Mode`.
    public static let modeKey = "modelUpdateMode"

    /// The one switch for updates (Settings > Models).
    public enum Mode: String, CaseIterable, Sendable {
        /// Nothing downloads on its own. Update and Prepare now still work.
        case off
        /// Downloads on its own while Hope is open; preparing waits for Prepare now.
        case downloadOnly
        /// Downloads on its own, then prepares while the phone is charging and cool.
        case downloadAndPrepare

        public var title: String {
            switch self {
            case .off: "Off"
            case .downloadOnly: "Download only"
            case .downloadAndPrepare: "Download and prepare while charging"
            }
        }

        /// The stored mode. With none saved, it follows the older "Download and prepare new models"
        /// switch (`legacyAutoPrep`, which defaults on).
        public static func stored(_ raw: String?, legacyAutoPrep: Bool) -> Mode {
            if let raw, let mode = Mode(rawValue: raw) { return mode }
            return legacyAutoPrep ? .downloadAndPrepare : .off
        }

        /// What the older automatic-download switch should read for this mode.
        public var downloadsOnItsOwn: Bool { self != .off }
    }

    /// The phone's thermal state, in the same order as `ProcessInfo.ThermalState`.
    public enum Heat: Int, Comparable, Sendable {
        case nominal, fair, serious, critical
        public static func < (a: Heat, b: Heat) -> Bool { a.rawValue < b.rawValue }
    }

    /// Whether the heavy prepare step may run now.
    public enum PrepareGate: Equatable, Sendable {
        case go
        /// Waiting for Prepare now (Download only, or updates Off).
        case waitForTap
        /// Waiting for the charger.
        case waitForCharger
        /// The phone is warm; it picks up when it has cooled.
        case waitToCool
    }

    /// `update` is true when a working photo model is already on the phone, so photos keep working
    /// while this waits. A first install (nothing to make photos with yet) is never held back.
    /// Prepare now skips the charger and the mode, but never runs on a hot phone.
    public static func prepareGate(update: Bool, mode: Mode, heat: Heat, charging: Bool, prepareNow: Bool) -> PrepareGate {
        if heat >= .serious { return .waitToCool }
        if !update || prepareNow { return .go }
        guard mode == .downloadAndPrepare else { return .waitForTap }
        if !charging { return .waitForCharger }
        if heat > .fair { return .waitToCool }
        return .go
    }

    /// Between packages of a prepare: stop and wait when the phone gets hot.
    public static func shouldPause(heat: Heat) -> Bool { heat >= .serious }

    /// True when `latest` names a release other than the one installed. A missing latest tag
    /// (no check yet, or it failed) is never an update.
    public static func isNewRelease(latest: String?, installed: String?) -> Bool {
        guard let latest = latest?.trimmingCharacters(in: .whitespacesAndNewlines), !latest.isEmpty else { return false }
        let have = installed?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return latest != have
    }

    /// Space an update needs while it runs: the downloaded packages, the compiled copy beside them
    /// (each package is removed only once compiled), and 1 GB for the phone itself.
    public static func spaceNeeded(downloadBytes: Int64) -> Int64 {
        max(0, downloadBytes) * 2 + (1 << 30)
    }

    public static func hasRoom(free: Int64, downloadBytes: Int64) -> Bool {
        free >= spaceNeeded(downloadBytes: downloadBytes)
    }

    /// The words for a space shortfall, or nil when there is room.
    public static func spaceProblem(free: Int64, downloadBytes: Int64) -> String? {
        guard !hasRoom(free: free, downloadBytes: downloadBytes) else { return nil }
        let short = spaceNeeded(downloadBytes: downloadBytes) - max(0, free)
        let words = ByteCountFormatter.string(fromByteCount: short, countStyle: .file)
        return "Free up \(words) on this phone first. An update keeps the current model working while the new one downloads and is prepared beside it."
    }

    /// What a model card on the Models screen shows.
    public enum CardStatus: Equatable, Sendable {
        case notInstalled
        case ready
        case updateReady(Int64)
        case downloading(Double)
        case waiting(PrepareGate)
        case preparing
        case failed(String)

        public var words: String {
            switch self {
            case .notInstalled: "Not installed"
            case .ready: "Ready"
            case .updateReady(let bytes): "Update ready (\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))"
            case .downloading(let f): "Downloading \(Int((min(1, max(0, f)) * 100).rounded()))%"
            case .waiting(.waitForCharger): "Downloaded. Prepares when charging"
            case .waiting(.waitToCool): "Waiting for the phone to cool down"
            case .waiting(.waitForTap): "Downloaded. Tap Prepare now"
            case .waiting(.go): "Preparing"
            case .preparing: "Preparing for this phone"
            case .failed(let why): why
            }
        }
    }

    /// The photo model card's status line. `checked` is false only for his private release when no
    /// check has run yet, so "up to date" is never claimed without one.
    public static func photoHeadline(_ status: CardStatus, checked: Bool) -> String {
        switch status {
        case .ready: checked ? "Installed, up to date" : "Installed"
        case .updateReady: "Update available"
        default: status.words
        }
    }

    /// The one button a card shows for its status.
    public enum Action: Equatable, Sendable {
        case download, update, stop, prepareNow, retry, none
    }

    public static func primaryAction(_ status: CardStatus) -> Action {
        switch status {
        case .notInstalled: .download
        case .updateReady: .update
        case .downloading, .preparing: .stop
        case .waiting(.waitToCool), .waiting(.go): .stop
        case .waiting: .prepareNow
        case .failed: .retry
        case .ready: .none
        }
    }
}
