import AppIntents
import HopeCore

/// Hope's Focus filter. He adds it to a Focus in iOS Settings > Focus > (a Focus) > Focus Filters > Hope and
/// picks what kind of Focus it is. When that Focus turns on, iOS tells Hope; when it turns off, iOS calls
/// again without a kind. Only the kind is kept (on the phone); she keeps replies short, and holds her own
/// messages during Work, Sleep and Driving. Not a Siri or Shortcuts action.
struct HopeFocusFilter: SetFocusFilterIntent {
    static var title: LocalizedStringResource = "Tell her about this Focus"
    static var description: IntentDescription? = IntentDescription("She keeps replies short, and holds her own messages during Work, Sleep and Driving.")

    @Parameter(title: "This Focus is")
    var kind: HopeFocusKind?

    var displayRepresentation: DisplayRepresentation {
        let label = kind.flatMap { WorldContext.FocusKind(rawValue: $0.rawValue)?.label } ?? "Choose a kind"
        return DisplayRepresentation(title: LocalizedStringResource(stringLiteral: label))
    }

    func perform() async throws -> some IntentResult {
        let value = kind.flatMap { WorldContext.FocusKind(rawValue: $0.rawValue) }
        await MainActor.run { WorldContextCenter.shared.focus = value }
        return .result()
    }
}

enum HopeFocusKind: String, AppEnum {
    case work, sleep, driving, personal, other

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Kind of Focus"
    static var caseDisplayRepresentations: [HopeFocusKind: DisplayRepresentation] = [
        .work: "Work",
        .sleep: "Sleep",
        .driving: "Driving",
        .personal: "Personal",
        .other: "Other",
    ]
}
