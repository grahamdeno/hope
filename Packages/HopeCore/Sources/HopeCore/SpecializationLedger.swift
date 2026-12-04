import Foundation

/// Which Neural Engine specializations belong to which installed photo model folder.
///
/// Core ML prepares (specializes) each photo model for this phone the first time it draws, which
/// takes minutes, and keeps that copy under Library/Caches. `CacheHygiene` removes older copies of
/// the same size. Different folders can have specializations of the same size (the square,
/// portrait and landscape packs of one model, or the current model and the one kept for Switch
/// back), so without this record the cleanup could delete a copy another folder still uses and
/// that folder would prepare again on its next picture.
///
/// The record is built from what appears in the cache while a folder draws. Paths are stored
/// relative to the caches folder and the app's home folder, because the app container's path can
/// change when the app is updated.
public struct SpecializationLedger: Codable, Equatable, Sendable {
    /// Folder (relative to home) -> specialization roots (relative to caches) -> bytes.
    public var entries: [String: [String: Int64]]

    public init(entries: [String: [String: Int64]] = [:]) {
        self.entries = entries
    }

    /// Updates the record after `folder` drew. Roots that appeared during the draw belong to it.
    /// A new root replaces an older root of the same size for that folder (that older copy was
    /// left behind, for example by an app or iOS update); other roots of the folder stay.
    ///
    /// A folder that drew without preparing anything and has no record yet was prepared before
    /// this record existed. It adopts every root no other folder has claimed. That can keep a
    /// leftover copy too long, which only costs space; it never lets a copy in use be removed.
    /// Its next prepare (after an app or iOS update) replaces the leftovers of the same size.
    public mutating func record(folder: String, before: [String: Int64], after: [String: Int64]) {
        let appeared = after.filter { before[$0.key] == nil }
        guard !appeared.isEmpty else {
            if entries[folder] == nil {
                let claimed = Set(entries.values.flatMap(\.keys))
                entries[folder] = after.filter { !claimed.contains($0.key) }
            }
            return
        }
        let newSizes = Set(appeared.values)
        var kept = (entries[folder] ?? [:]).filter { !newSizes.contains($0.value) }
        for (root, bytes) in appeared { kept[root] = bytes }
        entries[folder] = kept
    }

    /// Roots that must not be removed: every root recorded for a folder that is still installed.
    public func protectedRoots(folderExists: (String) -> Bool) -> Set<String> {
        var roots = Set<String>()
        for (folder, recorded) in entries where folderExists(folder) {
            roots.formUnion(recorded.keys)
        }
        return roots
    }

    /// Drops folders that are no longer installed and roots that are no longer on disk.
    public mutating func forget(folderExists: (String) -> Bool, rootExists: (String) -> Bool) {
        var next: [String: [String: Int64]] = [:]
        for (folder, recorded) in entries where folderExists(folder) {
            let present = recorded.filter { rootExists($0.key) }
            if !present.isEmpty { next[folder] = present }
        }
        entries = next
    }

    /// `path` relative to `base`, or nil when it is not inside it.
    public static func relative(_ url: URL, to base: URL) -> String? {
        let basePath = base.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        let prefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }
}
