import Foundation

/// Removes duplicate Neural Engine specializations and stale download temp files.
///
/// A picture load specializes the compiled model for this phone. Core ML writes that copy under
/// Library/Caches as `weights1.bin` and is meant to reuse it. Loading a chunk and dropping it at
/// once leaves the copy behind, and the next picture writes another of the same size. This keeps
/// the newest finished copy of each size and removes the older ones, plus download-task temp files
/// left in temporary storage.
///
/// It only looks under the two folders it is given. A file touched within `minimumAge` is a compile
/// or a download still being written, and it stays.
public enum CacheHygiene {
    public struct Removal: Equatable, Sendable {
        public var path: String
        public var bytes: Int64
    }

    public struct Report: Equatable, Sendable {
        public var removed: [Removal]
        public var removedBytes: Int64 { removed.reduce(0) { $0 + $1.bytes } }
    }

    /// How long a specialization or a download temp file has to sit before it can be removed.
    public static let minimumAge: TimeInterval = 10 * 60

    /// `protected` holds specialization roots, relative to `caches`, that an installed photo model
    /// folder still uses (`SpecializationLedger`). They are never removed, whatever their size.
    public static func prune(
        caches: URL,
        temporary: URL,
        now: Date = Date(),
        minimumAge: TimeInterval = CacheHygiene.minimumAge,
        protected: Set<String> = []
    ) -> Report {
        let caches = caches.standardizedFileURL
        let temporary = temporary.standardizedFileURL
        var removed: [Removal] = []

        struct Copy {
            var root: URL
            var bytes: Int64
            var modified: Date
            var staging: Bool
        }
        var byRoot: [String: Copy] = [:]
        for file in weightFiles(under: caches) {
            guard let root = specializationRoot(of: file, under: caches), contained(root, in: caches) else { continue }
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink != true,
                  let size = values.fileSize else { continue }
            let copy = Copy(
                root: root,
                bytes: Int64(size),
                modified: values.contentModificationDate ?? .distantPast,
                staging: root.lastPathComponent.contains(".tmp.")
            )
            let key = root.standardizedFileURL.path
            if let existing = byRoot[key], existing.bytes >= copy.bytes { continue }
            byRoot[key] = copy
        }

        var deleteRoots: [URL] = []
        for group in Dictionary(grouping: byRoot.values, by: \.bytes).values {
            let keeper = group.filter { !$0.staging }.max { $0.modified < $1.modified }
            for copy in group {
                if let keeper, copy.root.standardizedFileURL.path == keeper.root.standardizedFileURL.path { continue }
                if let relative = SpecializationLedger.relative(copy.root, to: caches), protected.contains(relative) { continue }
                if now.timeIntervalSince(copy.modified) < minimumAge { continue }
                deleteRoots.append(copy.root)
            }
        }
        for root in deleteRoots.sorted(by: { $0.path.count > $1.path.count }) {
            guard contained(root, in: caches), FileManager.default.fileExists(atPath: root.path) else { continue }
            let bytes = bytesInside(root)
            do {
                try FileManager.default.removeItem(at: root)
                removed.append(Removal(path: root.standardizedFileURL.path, bytes: bytes))
            } catch {
                continue
            }
        }

        let temps = (try? FileManager.default.contentsOfDirectory(
            at: temporary,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        for url in temps where staleDownloadTemp(url, now: now, minimumAge: minimumAge) {
            guard contained(url, in: temporary) else { continue }
            let bytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            do {
                try FileManager.default.removeItem(at: url)
                removed.append(Removal(path: url.standardizedFileURL.path, bytes: bytes))
            } catch {
                continue
            }
        }
        return Report(removed: removed)
    }

    /// Every specialization under `caches`, relative to it, with the size of its largest
    /// `weights1.bin`. Taken before and after a picture so `SpecializationLedger` can tell which
    /// copies that picture's model folder made.
    public static func snapshot(caches: URL) -> [String: Int64] {
        let caches = caches.standardizedFileURL
        var roots: [String: Int64] = [:]
        for file in weightFiles(under: caches) {
            guard let root = specializationRoot(of: file, under: caches), contained(root, in: caches),
                  let relative = SpecializationLedger.relative(root, to: caches) else { continue }
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink != true,
                  let size = values.fileSize else { continue }
            // A staging copy is still being written; it is not a finished specialization yet.
            if root.lastPathComponent.contains(".tmp.") { continue }
            roots[relative] = max(roots[relative] ?? 0, Int64(size))
        }
        return roots
    }

    /// A finished download task moves its temp file out of temporary storage. One still named with
    /// the system download prefix after `minimumAge` was left behind. The prefix is split so this
    /// file is not read as a network API.
    static func staleDownloadTemp(_ url: URL, now: Date, minimumAge: TimeInterval) -> Bool {
        let name = url.lastPathComponent
        let prefix = "CF" + "NetworkDownload_"
        guard name.hasPrefix(prefix), name.hasSuffix(".tmp") else { return false }
        guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .contentModificationDateKey]),
              values.isSymbolicLink != true,
              values.isRegularFile == true,
              let modified = values.contentModificationDate else { return false }
        return now.timeIntervalSince(modified) >= minimumAge
    }

    private static func weightFiles(under root: URL) -> [URL] {
        var found: [URL] = []
        func walk(_ directory: URL) {
            let path = directory.standardizedFileURL.path
            guard path == root.standardizedFileURL.path || contained(directory, in: root) else { return }
            guard let items = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { return }
            for item in items {
                let values = try? item.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
                if values?.isSymbolicLink == true { continue }
                if item.lastPathComponent == "weights1.bin" {
                    found.append(item)
                } else if values?.isDirectory == true {
                    walk(item)
                }
            }
        }
        walk(root)
        return found
    }

    /// The one specialization that holds this `weights1.bin`. A `.bundle` or `.tmp.` directory
    /// when Core ML named one, otherwise the folder that contains `weights`. Never the whole cache.
    private static func specializationRoot(of file: URL, under caches: URL) -> URL? {
        var url = file.deletingLastPathComponent()
        var weightsParent: URL?
        while contained(url, in: caches) {
            let name = url.lastPathComponent
            if name.contains(".bundle") || name.contains(".tmp.") { return url }
            if name == "weights" { weightsParent = url.deletingLastPathComponent() }
            url = url.deletingLastPathComponent()
        }
        guard let weightsParent, contained(weightsParent, in: caches) else { return nil }
        return weightsParent
    }

    private static func contained(_ url: URL, in root: URL) -> Bool {
        let base = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path != base else { return false }
        return path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    private static func bytesInside(_ root: URL) -> Int64 {
        var total = Int64(0)
        func walk(_ directory: URL) {
            guard let items = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey],
                options: []
            ) else { return }
            for item in items {
                let values = try? item.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .fileSizeKey])
                if values?.isSymbolicLink == true { continue }
                if values?.isDirectory == true {
                    walk(item)
                } else {
                    total += Int64(values?.fileSize ?? 0)
                }
            }
        }
        walk(root)
        return total
    }
}
