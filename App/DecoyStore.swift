import Foundation
import Security
import CryptoKit
import HopeCore

/// The decoy's secret pattern, kept only in this phone's Keychain (this device only, never synced,
/// readable only while the phone is unlocked). What's stored is a random salt and a SHA-256 of the
/// salted pattern, never the pattern itself and never in UserDefaults or a file.
enum DecoyPatternStore {
    private static let service = "com.grahamdeno.hope.decoy"
    private static let account = "pattern"
    private static let saltLength = 16

    static var isSet: Bool { readBlob() != nil }

    @discardableResult
    static func save(_ cells: [Int]) -> Bool {
        guard DecoyPattern.isUsable(cells) else { return false }
        var salt = Data(count: saltLength)
        let ok = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, saltLength, $0.baseAddress!) }
        guard ok == errSecSuccess else { return false }
        let blob = salt + digest(cells, salt: salt)
        remove()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
            kSecValueData as String: blob,
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func matches(_ cells: [Int]) -> Bool {
        guard DecoyPattern.isUsable(cells), let blob = readBlob(), blob.count > saltLength else { return false }
        let salt = blob.prefix(saltLength)
        let stored = blob.dropFirst(saltLength)
        let candidate = digest(cells, salt: Data(salt))
        // Constant-time compare.
        guard stored.count == candidate.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(stored, candidate) { diff |= a ^ b }
        return diff == 0
    }

    static func remove() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    private static func digest(_ cells: [Int], salt: Data) -> Data {
        var hasher = SHA256()
        hasher.update(data: salt)
        hasher.update(data: Data(DecoyPattern.encode(cells).utf8))
        return Data(hasher.finalize())
    }

    private static func readBlob() -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return data
    }
}

/// The journal's own notes, in Application Support/HopeDecoy. That folder is not Application
/// Support/Hope, so it is not part of the chat store, the photos, or the encrypted backup.
enum DecoyJournalDisk {
    static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "HopeDecoy", directoryHint: .isDirectory)
    }
    static var fileURL: URL { directory.appending(path: "journal.json") }

    static func load() -> DecoyJournal.Saved {
        guard let data = try? Data(contentsOf: fileURL) else { return .empty }
        return DecoyJournal.decode(data)
    }

    static func store(_ saved: DecoyJournal.Saved) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true,
                                attributes: [.protectionKey: FileProtectionType.complete])
        try? DecoyJournal.encode(saved).write(to: fileURL, options: [.atomic, .completeFileProtection])
        try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: directory.path)
        try? fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: fileURL.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var dir = directory
        var file = fileURL
        try? dir.setResourceValues(values)
        try? file.setResourceValues(values)
    }
}

/// The forgotten-pattern fallback. iPhone Settings > Apps > Hope has one switch, "Reset start screen"
/// (App/Settings.bundle). When it's on, the next time Hope comes to the front it turns the switch
/// back off and asks for Face ID or the phone's passcode; on success the decoy is turned off and the
/// pattern removed. Nothing about it shows on the decoy itself.
enum DecoyReset {
    static let key = "resetStartScreen"

    /// True once per request; clears the request so it never repeats.
    static func takeRequest() -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: key) else { return false }
        defaults.set(false, forKey: key)
        return true
    }
}

/// The start-up gate's one saved fact: whether the Z has been drawn. Absent means armed, so a new
/// install (and the first open after this update) starts on the decoy.
enum DecoyStartGate {
    static let doneKey = "startGateDone"

    static var isArmed: Bool { !UserDefaults.standard.bool(forKey: doneKey) }

    static func markDone() {
        UserDefaults.standard.set(true, forKey: doneKey)
    }
}
