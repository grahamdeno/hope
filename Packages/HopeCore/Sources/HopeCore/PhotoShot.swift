import Foundation

/// How close a chat photo is cropped. Closer crops are the default: a full-body shot only when he asks for one,
/// since wide shots came out small and low on detail and left room for a second figure.
public enum PhotoCrop: String, Codable, Sendable, CaseIterable {
    case waistUp = "waist up"
    case chestUp = "chest up"
    case thighsUp = "thighs up"
    case waistDown = "waist down"
    /// A close-up of one part of her he named (not her face). The part is in `PhotoShot.part`.
    case part = "close-up of a part"
    /// A close-up of her face.
    case closeUp = "close-up"
    case fullBody = "full body"

    /// The crop when neither he nor the photo line names one: thighs up (the "cowboy shot" tag
    /// illustrated models know well), close enough for detail, wide enough for a pose.
    public static let `default`: PhotoCrop = .thighsUp

    /// The broader framing the rest of the app uses (shapes, references, the director row, the negative).
    public var framing: ImagePrompt.Framing {
        switch self {
        case .waistUp, .chestUp, .thighsUp: .waistUp
        case .waistDown, .part: .detail
        case .closeUp: .closeUp
        case .fullBody: .fullBody
        }
    }

    /// Tighter (+1) or wider (-1). Part and waist-down shots keep their crop; the zoom changes how much
    /// is around the part instead (`DetailFraming`).
    public func zoomed(_ step: Int) -> PhotoCrop {
        let order: [PhotoCrop] = [.fullBody, .thighsUp, .waistUp, .chestUp, .closeUp]
        guard step != 0, let index = order.firstIndex(of: self) else { return self }
        return order[max(0, min(order.count - 1, index + step))]
    }
}

/// Which side of her the camera sees.
public enum PhotoView: String, Codable, Sendable, CaseIterable {
    case front, behind = "from behind", side

    /// The prompt tag. The front needs none.
    public var tag: String? {
        switch self {
        case .front: nil
        case .behind: "from behind"
        case .side: "from side"
        }
    }
}

/// One chat photo's crop, view and zoom, decided before the prompt is built.
public struct PhotoShot: Equatable, Sendable {
    public var crop: PhotoCrop
    public var part: String?
    public var view: PhotoView
    public var zoom: Int

    public init(crop: PhotoCrop, part: String? = nil, view: PhotoView = .front, zoom: Int = 0) {
        self.crop = crop
        self.part = crop == .waistDown ? "legs" : part
        self.view = view
        self.zoom = zoom
    }

    public var framing: ImagePrompt.Framing { crop.framing }

    /// The framing tags for the prompt: one short crop tag (no repeats), then the view.
    public var keywords: String {
        let crop: String
        switch self.crop {
        case .waistUp: crop = "upper body, waist up"
        case .chestUp: crop = "upper body, chest up"
        case .thighsUp: crop = "cowboy shot"
        case .waistDown: crop = "lower body, legs, head out of frame"
        case .part: crop = DetailFraming.keywords(part: part ?? "legs", zoom: zoom)
        case .closeUp: crop = "close-up"
        case .fullBody: crop = "full body"
        }
        return ([crop] + [view.tag].compactMap { $0 }).joined(separator: ", ")
    }
}

/// The three choices her photo line makes besides the description (FRAMING, VIEW, PEOPLE), carried at the
/// front of the photo's scene text as `{framing: …; view: …; people: …}` so they travel with the scene
/// (saved message, retries, follow-ons) without new storage. Never shown; `decode` strips it before the
/// scene reaches the image prompt.
public struct PhotoSlots: Equatable, Sendable {
    public var crop: PhotoCrop?
    public var part: String?
    public var view: PhotoView?
    public var withHim: Bool?

    public init(crop: PhotoCrop? = nil, part: String? = nil, view: PhotoView? = nil, withHim: Bool? = nil) {
        self.crop = crop
        self.part = part
        self.view = view
        self.withHim = withHim
    }

    public var isEmpty: Bool { crop == nil && view == nil && withHim == nil }

    // MARK: Reading her answer

    /// Her FRAMING value: one of the fixed crops, or nil when it isn't one.
    public static func cropValue(_ value: String) -> (PhotoCrop, String?)? {
        let lower = value.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .\"'*"))
        if let range = lower.range(of: "\\bclose[ -]?up of\\s+", options: .regularExpression) {
            var part = String(lower[range.upperBound...])
            part = part.replacingOccurrences(of: "^(her|your|my|the)\\s+", with: "", options: .regularExpression)
            part = part.split(whereSeparator: \.isWhitespace).prefix(3).joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: " ,.;"))
            if part.isEmpty || part == "face" || part == "my face" { return (.closeUp, nil) }
            return (.part, part)
        }
        if lower.range(of: "\\b(full[ -]?body|full[ -]?length)\\b", options: .regularExpression) != nil { return (.fullBody, nil) }
        if lower.range(of: "\\b(waist[ -]?down|lower body|hips down)\\b", options: .regularExpression) != nil { return (.waistDown, "legs") }
        if lower.range(of: "\\b(thighs?[ -]?up|cowboy shot|knees up)\\b", options: .regularExpression) != nil { return (.thighsUp, nil) }
        if lower.range(of: "\\b(chest[ -]?up|bust shot|shoulders up)\\b", options: .regularExpression) != nil { return (.chestUp, nil) }
        if lower.range(of: "\\b(waist[ -]?up|upper body|half[ -]?body)\\b", options: .regularExpression) != nil { return (.waistUp, nil) }
        if lower.range(of: "\\b(close[ -]?up|closeup|face)\\b", options: .regularExpression) != nil { return (.closeUp, nil) }
        return nil
    }

    /// Her VIEW value.
    public static func viewValue(_ value: String) -> PhotoView? {
        let lower = value.lowercased()
        if lower.range(of: "\\b(behind|back|rear)\\b", options: .regularExpression) != nil { return .behind }
        if lower.range(of: "\\b(side|profile)\\b", options: .regularExpression) != nil { return .side }
        if lower.range(of: "\\bfront\\b", options: .regularExpression) != nil { return .front }
        return nil
    }

    /// Her PEOPLE value: true for her and him, false for her alone.
    public static func peopleValue(_ value: String) -> Bool? {
        let lower = value.lowercased()
        if lower.range(of: "\\b(him|us|both|two of us|together|me and you|you and me)\\b", options: .regularExpression) != nil { return true }
        if lower.range(of: "\\b(me|alone|just me|only me|myself)\\b", options: .regularExpression) != nil { return false }
        return nil
    }

    /// Reads FRAMING:, VIEW: and PEOPLE: lines from her answer.
    public static func parse(lines raw: String) -> PhotoSlots {
        var slots = PhotoSlots()
        for line in raw.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: " *\t"))
            let lower = trimmed.lowercased()
            func value(_ label: String) -> String? {
                lower.hasPrefix(label) ? String(trimmed.dropFirst(label.count)) : nil
            }
            if let v = value("framing:"), slots.crop == nil, let hit = cropValue(v) {
                slots.crop = hit.0
                slots.part = hit.1
            } else if let v = value("view:"), slots.view == nil {
                slots.view = viewValue(v)
            } else if let v = value("people:"), slots.withHim == nil {
                slots.withHim = peopleValue(v)
            }
        }
        return slots
    }

    /// True for a FRAMING:, VIEW: or PEOPLE: line (so it is never read as the description).
    public static func isSlotLine(_ line: Substring) -> Bool {
        let lower = line.trimmingCharacters(in: CharacterSet(charactersIn: " *\t")).lowercased()
        return lower.hasPrefix("framing:") || lower.hasPrefix("view:") || lower.hasPrefix("people:")
    }

    // MARK: Carrying them in the scene

    public func encode(onto scene: String) -> String {
        guard !isEmpty else { return scene }
        var fields: [String] = []
        if let crop {
            fields.append("framing: " + (crop == .part ? "close-up of \(part ?? "")" : crop.rawValue))
        }
        if let view { fields.append("view: \(view.rawValue)") }
        if let withHim { fields.append("people: " + (withHim ? "me and him" : "me")) }
        return "{" + fields.joined(separator: "; ") + "} " + scene
    }

    /// The slots at the front of a scene, and the scene without them.
    public static func decode(_ scene: String) -> (slots: PhotoSlots, scene: String) {
        guard let range = scene.range(of: "^\\s*\\{[^{}]*\\}\\s*", options: .regularExpression) else {
            return (PhotoSlots(), scene)
        }
        let inside = scene[range].trimmingCharacters(in: CharacterSet(charactersIn: " {}\n\t"))
        var slots = PhotoSlots()
        for field in inside.split(separator: ";") {
            let parts = field.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            switch parts[0].lowercased() {
            case "framing": if let hit = cropValue(parts[1]) { slots.crop = hit.0; slots.part = hit.1 }
            case "view": slots.view = viewValue(parts[1])
            case "people": slots.withHim = peopleValue(parts[1])
            default: break
            }
        }
        // Not a slot block (no known field): leave the scene as it was.
        guard !slots.isEmpty else { return (PhotoSlots(), scene) }
        return (slots, String(scene[range.upperBound...]))
    }
}
