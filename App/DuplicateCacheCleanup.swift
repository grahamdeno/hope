import Foundation
import HopeCore

/// The Settings switch for removing duplicate model caches. On by default: it keeps the newest
/// specialized copy and removes older ones, so the next picture can reuse that copy instead of
/// compiling again. Off leaves every copy until he taps Clear caches.
enum DuplicateCacheCleanup {
    static let key = "removeDuplicateModelCaches"

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    /// Runs off the main thread. Skips the pass while a picture is loading, so a compile still
    /// open is not removed from under it.
    static func runIfEnabled() {
        guard enabled else { return }
        let caches = URL.cachesDirectory
        let temporary = FileManager.default.temporaryDirectory
        Task.detached(priority: .utility) {
            guard !ImageEngine.shared.activity.isBusy else { return }
            _ = CacheHygiene.prune(caches: caches, temporary: temporary)
        }
    }
}
