import Foundation
import HopeCore

/// Removes duplicate model caches, always (the Settings switch was removed 2026-12-04). It keeps the
/// newest specialized copy and removes older ones, so the next picture can reuse that copy instead
/// of compiling again. Installed models in Application Support are never touched.
enum DuplicateCacheCleanup {
    static let key = "removeDuplicateModelCaches"

    static var enabled: Bool { true }

    /// Runs off the main thread. Skips the pass while a picture is loading, so a compile still
    /// open is not removed from under it.
    static func runIfEnabled() {
        guard enabled else { return }
        let caches = URL.cachesDirectory
        let temporary = FileManager.default.temporaryDirectory
        Task.detached(priority: .utility) {
            guard !ImageEngine.shared.activity.isBusy else { return }
            _ = CacheHygiene.prune(caches: caches, temporary: temporary, protected: SpecializationRecord.protectedRoots())
        }
    }
}
