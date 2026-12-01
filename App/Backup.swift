import Foundation
import HopeCore

/// His encrypted backup: one file with everything in Application Support/Hope except the downloaded
/// models (the store with chats, memories, persona and comics, the Images folder with her photos, his
/// captions library, room and reference photos), plus Hope's own settings. Encrypted on the phone with
/// his passphrase (`BackupArchive`: PBKDF2-SHA256 key, AES-256-GCM). It is only ever written to a
/// temporary file that is excluded from backups and handed to the Files sheet, which he points
/// wherever he wants; nothing goes to iCloud on its own.
///
/// Restoring unpacks the file next to the live data and swaps it in the next time Hope opens, before
/// the store is opened (the open store can't be replaced under itself).
enum HopeBackup {
    static let fileExtension = "hopebackup"
    static let settingsName = "Settings.plist"
    /// Top-level folders that are never in a backup: the downloaded models.
    static let excluded: Set<String> = ["Models"]

    static var restoreDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Hope-restore", directoryHint: .isDirectory)
    }
    static var restoreMarker: URL { restoreDirectory.appending(path: ".complete") }

    /// Every file to back up, by its path inside Application Support/Hope.
    static func files() -> [(path: String, url: URL)] {
        let root = Storage.directory.standardizedFileURL
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return [] }
        var out: [(String, URL)] = []
        for case let url as URL in walker {
            let path = url.standardizedFileURL.path.replacingOccurrences(of: root.path + "/", with: "")
            if let top = path.split(separator: "/").first, excluded.contains(String(top)) {
                walker.skipDescendants()
                continue
            }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
            out.append((path, url))
        }
        return out.sorted { $0.0 < $1.0 }
    }

    /// Hope's own settings (no Apple keys, nothing secret: the model token lives in the Keychain).
    static func settingsSnapshot() -> Data? {
        let all = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:]
        let mine = all.filter { !$0.key.hasPrefix("Apple") && !$0.key.hasPrefix("NS") && !$0.key.hasPrefix("com.apple") }
        return try? PropertyListSerialization.data(fromPropertyList: mine, format: .binary, options: 0)
    }

    /// Writes the encrypted backup to a temporary file and returns it.
    static func export(passphrase: String, progress: @escaping @Sendable (Double) -> Void) throws -> URL {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appending(path: "backup-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        var list = files()
        if let settings = settingsSnapshot() {
            let url = work.appending(path: settingsName)
            try settings.write(to: url, options: [.completeFileProtection])
            list.append((settingsName, url))
        }
        let stamp = Date().formatted(.iso8601.year().month().day())
        let output = work.appending(path: "Hope-\(stamp).\(fileExtension)")
        try BackupArchive.write(files: list, to: output, passphrase: passphrase, progress: progress)
        try? fm.removeItem(at: work.appending(path: settingsName))
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = output
        try? target.setResourceValues(values)
        try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: output.path)
        return output
    }

    enum RestoreError: LocalizedError {
        case noStore
        var errorDescription: String? { "That backup has no conversation store in it." }
    }

    /// Unpacks and checks a backup; it's swapped in the next time Hope opens.
    static func stageRestore(from file: URL, passphrase: String, progress: @escaping @Sendable (Double) -> Void) throws {
        let fm = FileManager.default
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        try? fm.removeItem(at: restoreDirectory)
        try fm.createDirectory(at: restoreDirectory, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.complete])
        Storage.protect(restoreDirectory)
        do {
            let written = try BackupArchive.read(file, passphrase: passphrase, into: restoreDirectory, progress: progress)
            guard written.contains("Hope.store") else { throw RestoreError.noStore }
            try Data().write(to: restoreMarker)
        } catch {
            try? fm.removeItem(at: restoreDirectory)
            throw error
        }
    }

    static var restorePending: Bool { FileManager.default.fileExists(atPath: restoreMarker.path) }

    /// At launch, before the store opens: swaps a checked restore in. The downloaded models stay.
    static func applyPendingRestore() {
        let fm = FileManager.default
        guard restorePending else { return }
        let live = URL.applicationSupportDirectory.appending(path: "Hope", directoryHint: .isDirectory)
        let replaced = URL.applicationSupportDirectory.appending(path: "Hope-replaced", directoryHint: .isDirectory)
        try? fm.removeItem(at: restoreMarker)
        let settingsURL = restoreDirectory.appending(path: settingsName)
        if let data = try? Data(contentsOf: settingsURL),
           let values = try? PropertyListSerialization.propertyList(from: data, options: .init(), format: nil) as? [String: Any] {
            for (key, value) in values { UserDefaults.standard.set(value, forKey: key) }
        }
        try? fm.removeItem(at: settingsURL)
        try? fm.removeItem(at: replaced)
        do {
            if fm.fileExists(atPath: live.path) {
                try fm.moveItem(at: live, to: replaced)
                // The models were never in the backup: keep the ones on the phone.
                let models = replaced.appending(path: "Models")
                if fm.fileExists(atPath: models.path) {
                    try? fm.removeItem(at: restoreDirectory.appending(path: "Models"))
                    try fm.moveItem(at: models, to: restoreDirectory.appending(path: "Models"))
                }
            }
            try fm.moveItem(at: restoreDirectory, to: live)
            try? fm.removeItem(at: replaced)
        } catch {
            // Put the old data back if the swap didn't finish.
            if !fm.fileExists(atPath: live.path), fm.fileExists(atPath: replaced.path) { try? fm.moveItem(at: replaced, to: live) }
        }
        Storage.protect(live)
    }
}
