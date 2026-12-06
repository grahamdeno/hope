import Foundation

/// Her profile file: her personal details only (the persona fields, her core sheet, how she texts,
/// names that must never come up, and which photo model draws her). Importing it overwrites those
/// details and nothing else: chats, memories, photos, library, rooms, models and every other setting
/// stay as they are. The text in the file is his; none of it lives in the repo.
public struct ProfileFile: Sendable, Equatable, Codable {
    public static let format = "hope-profile"
    public static let currentVersion = 1

    public struct PhotoModel: Sendable, Equatable, Codable {
        /// An `ImageModelSpec.Kind` raw value, such as "character".
        public var kind: String
        /// The release that model must come from. The switch is offered only when this build installs it.
        public var release: String?
        public init(kind: String, release: String? = nil) {
            self.kind = kind
            self.release = release
        }
    }

    public var format: String
    public var version: Int
    /// Persona fields by `PersonaProfile.Field` raw value. Unknown keys are ignored.
    public var persona: [String: String]
    public var coreSheet: String?
    public var voiceExamples: [String]?
    public var neverMention: [String]?
    public var photoModel: PhotoModel?

    public init(
        persona: [String: String] = [:],
        coreSheet: String? = nil,
        voiceExamples: [String]? = nil,
        neverMention: [String]? = nil,
        photoModel: PhotoModel? = nil
    ) {
        self.format = Self.format
        self.version = Self.currentVersion
        self.persona = persona
        self.coreSheet = coreSheet
        self.voiceExamples = voiceExamples
        self.neverMention = neverMention
        self.photoModel = photoModel
    }

    public enum ReadError: LocalizedError, Equatable {
        case notAProfile
        case newerVersion(Int)
        public var errorDescription: String? {
            switch self {
            case .notAProfile: "That file isn't a Hope profile."
            case .newerVersion(let v): "That profile was made by a newer Hope (version \(v)). Update Hope first."
            }
        }
    }

    public static func read(_ data: Data) throws -> ProfileFile {
        guard let file = try? JSONDecoder().decode(ProfileFile.self, from: data), file.format == format else {
            throw ReadError.notAProfile
        }
        guard file.version <= currentVersion else { throw ReadError.newerVersion(file.version) }
        return file
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// Her personal details as they sit on the phone: what a profile import may change, and what an undo
/// puts back. Nothing outside this struct is ever read or written by an import.
public struct HerDetails: Sendable, Equatable, Codable {
    public var profile: PersonaProfile
    public var coreSheet: String
    public var voiceExamplesText: String
    /// The "Never mention" list, comma separated, as typed.
    public var neverMentionNames: String

    public init(profile: PersonaProfile = PersonaProfile(), coreSheet: String = "", voiceExamplesText: String = "", neverMentionNames: String = "") {
        self.profile = profile
        self.coreSheet = coreSheet
        self.voiceExamplesText = voiceExamplesText
        self.neverMentionNames = neverMentionNames
    }

    /// The profile file that recreates these details (export).
    public func profileFile(photoModel: ProfileFile.PhotoModel?) -> ProfileFile {
        var persona: [String: String] = [:]
        for field in PersonaProfile.Field.allCases where !profile[field].isEmpty {
            persona[field.rawValue] = profile[field]
        }
        let lines = voiceExamplesText.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let names = ProfileImport.names(neverMentionNames)
        return ProfileFile(
            persona: persona,
            coreSheet: coreSheet.isEmpty ? nil : coreSheet,
            voiceExamples: lines.isEmpty ? nil : lines,
            neverMention: names.isEmpty ? nil : names,
            photoModel: photoModel
        )
    }
}

public enum ProfileImport {
    public enum Change: Sendable, Equatable {
        case filled
        case replaced
        case same
    }

    public struct Line: Sendable, Equatable, Identifiable {
        public var id: String
        public var label: String
        public var change: Change
    }

    public struct Plan: Sendable, Equatable {
        public var result: HerDetails
        public var lines: [Line]
        public var changesAnything: Bool { lines.contains { $0.change != .same } }
    }

    /// What importing `file` does to `current`. A detail the file carries (non-blank) overwrites hers;
    /// a detail the file leaves out or leaves blank stays as it is. "Never mention" names are only ever
    /// added, so a name he blocked stays blocked.
    public static func plan(_ file: ProfileFile, onto current: HerDetails, labels: [PersonaProfile.Field: String] = [:]) -> Plan {
        var result = current
        var lines: [Line] = []

        func change(_ old: String, _ new: String) -> Change {
            if old == new { return .same }
            return old.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .filled : .replaced
        }

        for field in PersonaProfile.Field.allCases {
            guard let value = file.persona[field.rawValue], !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            lines.append(Line(id: field.rawValue, label: labels[field] ?? field.rawValue, change: change(current.profile[field], value)))
            result.profile[field] = value
        }
        if let sheet = file.coreSheet, !sheet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append(Line(id: "coreSheet", label: "Who she is", change: change(current.coreSheet, sheet)))
            result.coreSheet = sheet
        }
        if let examples = file.voiceExamples?.map({ $0.trimmingCharacters(in: .whitespaces) }).filter({ !$0.isEmpty }), !examples.isEmpty {
            let text = examples.joined(separator: "\n")
            lines.append(Line(id: "voiceExamples", label: "How she texts", change: change(current.voiceExamplesText, text)))
            result.voiceExamplesText = text
        }
        if let added = file.neverMention, !added.isEmpty {
            let merged = mergeNames(current.neverMentionNames, added)
            lines.append(Line(id: "neverMention", label: "Never mention", change: change(current.neverMentionNames, merged)))
            result.neverMentionNames = merged
        }
        return Plan(result: result, lines: lines)
    }

    static func names(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// His names first, as typed; new names added once each (case-insensitive).
    static func mergeNames(_ current: String, _ added: [String]) -> String {
        var list = names(current)
        var seen = Set(list.map { $0.lowercased() })
        for name in added.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !name.isEmpty {
            if seen.insert(name.lowercased()).inserted { list.append(name) }
        }
        let joined = list.joined(separator: ", ")
        return joined == names(current).joined(separator: ", ") ? current : joined
    }

    /// Whether the file's photo model can be switched to on this build: the kind exists, and when the
    /// file names a release, it's the one this build installs for that kind.
    public static func photoModelKind(_ model: ProfileFile.PhotoModel?) -> ImageModelSpec.Kind? {
        guard let model, let kind = ImageModelSpec.Kind(rawValue: model.kind) else { return nil }
        if let release = model.release, kind == .character, release != CharacterModel.tag { return nil }
        return kind
    }
}
