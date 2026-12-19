import Foundation
import UIKit

/// A trail for comics made overnight. Each step a comic reaches (writing page 2, drawing panel 5…) is
/// kept on the phone with the memory left and whether Hope was in front, and it's cleared when the job
/// ends. If iOS closes Hope part-way (memory, or the background time), the next start finds the step
/// still there and says so in the engine log (Settings > Models > Advanced), so the cause can be read
/// from the phone instead of guessed.
@MainActor
enum ComicRunTrace {
    private static let key = "comicRunTrace"
    private static var checked = false

    private struct Mark: Codable {
        var comicID: UUID
        var step: String
        var at: Date
        var freeMB: Int
        var inFront: Bool
    }

    private static var freeMB: Int { Int(LLMEngine.availableMemory >> 20) }
    private static var inFront: Bool { UIApplication.shared.applicationState != .background }

    /// A comic job reached a new step.
    static func step(_ id: UUID, _ step: String) {
        let mark = Mark(comicID: id, step: step, at: Date(), freeMB: freeMB, inFront: inFront)
        if let last = load(), last.comicID == id, last.step == step { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(mark), forKey: key)
        EngineLog.add("comic: \(step) (\(mark.inFront ? "in front" : "background"), \(mark.freeMB) MB free)")
    }

    /// The job ended on its own (finished, stopped or set aside): nothing to report next start.
    static func ended(_ id: UUID, _ how: String) {
        guard let last = load(), last.comicID == id else { return }
        UserDefaults.standard.removeObject(forKey: key)
        EngineLog.add("comic: \(how)")
    }

    /// Once per start: a step left behind means Hope was closed while a comic was being made.
    static func reportIfClosedMidRun() {
        guard !checked else { return }
        checked = true
        guard let last = load() else { return }
        UserDefaults.standard.removeObject(forKey: key)
        let when = last.at.formatted(date: .omitted, time: .shortened)
        EngineLog.add("comic: Hope was closed (by iOS, or swiped away) at \(when) while \(last.step.lowercased()) "
            + "(\(last.inFront ? "in front" : "in the background"), \(last.freeMB) MB free then); it carries on from there")
    }

    private static func load() -> Mark? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Mark.self, from: $0) }
    }
}
