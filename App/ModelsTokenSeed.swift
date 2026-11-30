import Foundation

/// The read-only token for the private model release, built into TestFlight builds so it doesn't
/// have to be pasted. The TestFlight workflow fills these in at build time from the
/// HOPE_MODELS_TOKEN Actions secret (masked, never printed); in the repository they always stay
/// empty, which the privacy guard checks. On first launch the token moves into the Keychain; the
/// Settings field still overrides it.
enum ModelsTokenSeed {
    static let key: [UInt8] = []
    static let bytes: [UInt8] = []

    static var token: String? {
        guard !bytes.isEmpty, bytes.count == key.count else { return nil }
        let clean = String(decoding: zip(bytes, key).map { $0 ^ $1 }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    /// Puts the built-in token in the Keychain once, unless he has his own there or removed it.
    static func seedKeychainIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: "privateTokenRemovedByHim"),
              PrivateModelToken.read() == nil, let token else { return }
        _ = PrivateModelToken.save(token)
    }
}
