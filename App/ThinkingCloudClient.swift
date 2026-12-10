import Foundation
import Security
import Observation
import SwiftUI
import HopeCore

/// His Anthropic API key for deeper thinking (talk mode). Kept only in this phone's Keychain (this device
/// only, not synced, readable after first unlock); never written to a file, a log or UserDefaults.
enum ClaudeKey {
    private static let service = "com.grahamdeno.hope.claude"
    private static let account = "anthropic-api-key"

    static var isSaved: Bool { read() != nil }

    static func save(_ key: String) -> Bool {
        let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let data = clean.data(using: .utf8) else { return false }
        remove()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
            kSecValueData as String: data,
        ]
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func remove() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Deeper thinking: while talk mode is thoughtful, Claude writes her reply (rules and what goes out in
/// HopeCore `ThinkingCloud`). One HTTPS POST per thoughtful reply to api.anthropic.com with his key;
/// ephemeral session, no cookies, cellular and Low Data Mode allowed (his rule). Any failure, a refusal
/// or no signal means Wren answers on the phone as usual.
@MainActor
@Observable
final class ThinkingCloudCenter {
    static let shared = ThinkingCloudCenter()

    private static let onKey = "thinkingCloud.on"

    /// His switch (on by default once a key is saved).
    var isOn: Bool { didSet { UserDefaults.standard.set(isOn, forKey: Self.onKey) } }
    private(set) var keySaved: Bool
    /// The last result, for his settings page ("Last reply from Claude at 9:41 PM", or the error).
    private(set) var lastNote: String?

    private init() {
        isOn = UserDefaults.standard.object(forKey: Self.onKey) as? Bool ?? true
        keySaved = ClaudeKey.isSaved
    }

    /// True when a thoughtful reply should try Claude first.
    var ready: Bool { isOn && keySaved }

    func saveKey(_ key: String) -> Bool {
        keySaved = ClaudeKey.save(key)
        lastNote = nil
        return keySaved
    }

    func removeKey() {
        ClaudeKey.remove()
        keySaved = false
        lastNote = nil
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        // His rule: nothing in Hope waits for Wi-Fi.
        config.allowsCellularAccess = true
        config.allowsExpensiveNetworkAccess = true
        config.allowsConstrainedNetworkAccess = true
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = ThinkingCloud.timeout
        config.timeoutIntervalForResource = ThinkingCloud.timeout
        return URLSession(configuration: config)
    }()

    /// Her reply from Claude, or nil when Wren should answer on the phone (no key, no signal, an error,
    /// a refusal, or nothing that may leave the phone). Logs only the outcome, never text or the key.
    /// Only `ThinkingCloud.systemPrompt` and `ThinkingCloud.turns` decide what leaves the phone.
    /// `held`: his hard switch is on, and `history` holds only what was said since he turned it on; those
    /// turns go out unscreened (`ThinkingCloud.sessionTurns`). Otherwise the screened recent turns
    /// (`ThinkingCloud.turns`).
    func reply(profile: PersonaProfile, coreSheet: String, voiceExamples: [String], userName: String,
               history: [PromptMessage], held: Bool = false) async -> String? {
        guard ready, let key = ClaudeKey.read(), let url = URL(string: ThinkingCloud.endpoint) else { return nil }
        guard let turns = held ? ThinkingCloud.sessionTurns(history) : ThinkingCloud.turns(history) else {
            EngineLog.add("deeper thinking: his message stays on the phone; Wren answered")
            return nil
        }
        let system = ThinkingCloud.systemPrompt(profile: profile, coreSheet: coreSheet, voiceExamples: voiceExamples, userName: userName)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        for (field, value) in ThinkingCloud.headers(apiKey: key) { request.setValue(value, forHTTPHeaderField: field) }
        do {
            request.httpBody = try ThinkingCloud.requestBody(system: system, turns: turns)
            let (data, response) = try await Self.session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                let message = ThinkingCloud.errorMessage(from: data)
                lastNote = "Claude answered with an error (\(status))\(message.map { ": " + $0 } ?? ""). She answered on the phone."
                EngineLog.add("deeper thinking: Claude error \(status); Wren answered on the phone")
                return nil
            }
            let text = try ThinkingCloud.reply(from: data)
            lastNote = "Last reply from Claude at \(Date().formatted(date: .omitted, time: .shortened))."
            EngineLog.add("deeper thinking: reply from Claude")
            return text
        } catch ThinkingCloud.Failure.refused {
            lastNote = "Claude declined the last one. She answered on the phone."
            EngineLog.add("deeper thinking: Claude declined; Wren answered on the phone")
        } catch {
            lastNote = "Couldn't reach Claude (\((error as? URLError)?.code.rawValue.description ?? "no answer")). She answered on the phone."
            EngineLog.add("deeper thinking: Claude unreachable; Wren answered on the phone")
        }
        return nil
    }
}

/// Her mind > Deeper thinking: his Anthropic API key and the on/off switch.
struct ThinkingCloudSettingsView: View {
    @State private var center = ThinkingCloudCenter.shared
    @State private var key = ""
    @State private var saveFailed = false

    var body: some View {
        Form {
            Section {
                Toggle("Use Claude when she's thoughtful", isOn: $center.isOn)
                    .disabled(!center.keySaved)
            } footer: {
                Text("When talk mode turns thoughtful, Claude writes her reply for deeper answers on ideas and books. With no signal or any problem, she answers on the phone as usual.")
            }
            Section {
                if center.keySaved {
                    LabeledContent("Anthropic API key", value: "Saved in Keychain")
                    Button("Remove key", role: .destructive) { center.removeKey() }
                } else {
                    SecureField("Paste your Anthropic API key", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Save key") {
                        saveFailed = !center.saveKey(key)
                        key = ""
                    }
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if saveFailed { Text("Couldn't save the key.").font(.footnote).foregroundStyle(.red) }
                }
            } footer: {
                Text("Kept only in this phone's Keychain. Billed to your Anthropic account (a few cents a day in normal use).")
            }
            Section {
                if let note = center.lastNote {
                    Text(note).font(.footnote)
                }
            } header: {
                Text("What goes to Claude")
            } footer: {
                Text("Her name and the parts of her character with no intimate or family words, plus messages. When the chat turns thoughtful on its own: recent messages with no intimate or family words. With Thoughtful switched on in the chat: every message said since you switched it on, as written (except anything that puts a child or your family next to something sexual). Never memories, photos, your calendar, health or location. Anthropic's own usage policies apply, so Claude may decline some messages; she then answers on the phone.")
            }
        }
        .navigationTitle("Deeper thinking")
    }
}
