import Foundation

/// The step-by-step guide shown when a new model is available or being set up (Graham, 2026-12-05:
/// "a set of popup prompt steps should walk me through what needs done so that I'm not guessing").
///
/// Every check mark comes from real state on the phone (the download, its checksum, the prepare
/// step, which model is in use, and a reply or photo that actually finished with it). The guide
/// itself never loads a model or draws a test picture: the next real reply or photo is the test,
/// so it adds no warm-up and never has two models in memory.
public enum ModelGuide {
    public enum Mark: String, Sendable, Equatable {
        /// Checked: this step is finished.
        case done
        /// What to do (or what is happening) now.
        case now
        /// Waiting on something outside his control (the charger, a cool phone).
        case waiting
        /// Not reached yet.
        case todo
        /// Stopped with an error; the step's action tries again.
        case failed
    }

    /// The one button a step can offer.
    public enum Action: String, Sendable, Equatable {
        case download, stop, retry, use, prepareNow
        /// Close the guide and use the app normally (send a message, ask for a photo).
        case gotIt
        /// Open her voice list (play samples, pick one).
        case chooseVoice
    }

    public struct Step: Sendable, Equatable, Identifiable {
        public let id: String
        public let title: String
        public let detail: String
        public let mark: Mark
        public let action: Action?
        /// Nice to have; never holds the guide open (a shape pack may not be published for every model).
        public let optional: Bool

        public init(id: String, title: String, detail: String, mark: Mark, action: Action? = nil, optional: Bool = false) {
            self.id = id
            self.title = title
            self.detail = detail
            self.mark = mark
            self.action = action
            self.optional = optional
        }
    }

    /// Chat models that are new in this build: the guide opens once on its own for each one that
    /// isn't on the phone yet. Add a model's `HostedModel.id` here when a build adds it.
    public static let newChatModelIDs: [String] = [HostedCatalog.wren2.id, HostedCatalog.wren22.id]

    /// Every required step is checked.
    public static func isComplete(_ steps: [Step]) -> Bool {
        steps.allSatisfy { $0.optional || $0.mark == .done }
    }

    /// "Step 3 of 5" for the Models screen banner: the first required step not yet checked.
    public static func progress(_ steps: [Step]) -> (current: Int, total: Int) {
        let required = steps.filter { !$0.optional }
        let index = required.firstIndex { $0.mark != .done } ?? required.count - 1
        return (min(index + 1, required.count), required.count)
    }

    // MARK: Chat model

    public enum DownloadPhase: Sendable, Equatable {
        case missing
        case downloading(Double, String?)
        /// All parts are down; the joined file is being checked.
        case checking
        case ready
        case failed(String)
    }

    public struct ChatInput: Sendable, Equatable {
        public var name: String
        public var sizeText: String
        public var download: DownloadPhase
        /// She is set to run on this model.
        public var isChosen: Bool
        /// The chat engine loaded this model's file since he switched to it.
        public var loadedSinceSwitch: Bool
        /// A reply finished with this model since he switched to it.
        public var repliedSinceSwitch: Bool

        public init(name: String, sizeText: String, download: DownloadPhase, isChosen: Bool,
                    loadedSinceSwitch: Bool, repliedSinceSwitch: Bool) {
            self.name = name
            self.sizeText = sizeText
            self.download = download
            self.isChosen = isChosen
            self.loadedSinceSwitch = loadedSinceSwitch
            self.repliedSinceSwitch = repliedSinceSwitch
        }
    }

    public static func chatSteps(_ input: ChatInput) -> [Step] {
        let name = input.name
        let downloaded = input.download == .ready
        var steps: [Step] = []

        switch input.download {
        case .missing:
            steps.append(Step(id: "download", title: "Download \(name)",
                              detail: "About \(input.sizeText). It keeps going if you leave Hope and picks up where it stopped. Nothing is loaded while it downloads.",
                              mark: .now, action: .download))
        case .downloading(let fraction, let detail):
            let percent = Int((min(1, max(0, fraction)) * 100).rounded())
            steps.append(Step(id: "download", title: "Download \(name)",
                              detail: "\(percent)%" + (detail.map { " · \($0)" } ?? "") + ". You can leave this screen; it keeps going.",
                              mark: .now, action: .stop))
        case .checking, .ready:
            steps.append(Step(id: "download", title: "Download \(name)", detail: "Downloaded.", mark: .done))
        case .failed(let why):
            steps.append(Step(id: "download", title: "Download \(name)",
                              detail: why + " Try again carries on from what already came down.",
                              mark: .failed, action: .retry))
        }

        switch input.download {
        case .ready:
            steps.append(Step(id: "checksum", title: "Checksum verified",
                              detail: "Every part and the joined file matched the SHA-256 built into this app.", mark: .done))
        case .checking:
            steps.append(Step(id: "checksum", title: "Checksum verified",
                              detail: "Joining the parts and checking the whole file…", mark: .now))
        default:
            steps.append(Step(id: "checksum", title: "Checksum verified",
                              detail: "Checked on its own as soon as the download finishes.", mark: .todo))
        }

        if downloaded && input.isChosen {
            steps.append(Step(id: "switch", title: "Switch her to \(name)",
                              detail: "She runs on \(name). The model you switched from stays on the phone so you can switch back.",
                              mark: .done))
        } else if downloaded {
            steps.append(Step(id: "switch", title: "Switch her to \(name)",
                              detail: "Only one chat model is loaded at a time. The one she runs on now stays on the phone so you can switch back.",
                              mark: .now, action: .use))
        } else {
            steps.append(Step(id: "switch", title: "Switch her to \(name)",
                              detail: "Available once it's downloaded and checked.", mark: .todo))
        }

        let switched = downloaded && input.isChosen
        let firstMessage = "Close this and send her any message. Her first reply loads \(name), so it takes a little longer than usual."
        if switched && input.loadedSinceSwitch {
            steps.append(Step(id: "load", title: "Loaded on this phone", detail: "\(name) loaded without a problem.", mark: .done))
        } else if switched {
            steps.append(Step(id: "load", title: "Loaded on this phone", detail: firstMessage, mark: .now, action: .gotIt))
        } else {
            steps.append(Step(id: "load", title: "Loaded on this phone",
                              detail: "Happens on her next reply after the switch. Nothing loads before that.", mark: .todo))
        }

        if switched && input.repliedSinceSwitch {
            steps.append(Step(id: "test", title: "Test reply works", detail: "She replied on \(name). You're all set.", mark: .done))
        } else if switched && input.loadedSinceSwitch {
            steps.append(Step(id: "test", title: "Test reply works",
                              detail: "Loaded; waiting for her reply to finish.", mark: .now, action: .gotIt))
        } else {
            steps.append(Step(id: "test", title: "Test reply works",
                              detail: "Checked when her first reply on \(name) finishes.", mark: .todo))
        }
        return steps
    }

    // MARK: Photo model

    public enum PhotoPhase: Sendable, Equatable {
        /// Newer than what's on the phone (or not on the phone yet): ready to download.
        case available
        case downloading(Double, String?)
        /// Downloaded and checked; waiting before the heavy prepare step (charger, cool phone, or a tap).
        case waiting(String)
        case preparing(String?)
        /// Prepared and moved into place.
        case installed
        case failed(String)
    }

    public enum ExtraPhase: Sendable, Equatable {
        case missing, working, ready, failed
    }

    public struct PhotoInput: Sendable, Equatable {
        public var name: String
        public var phase: PhotoPhase
        /// Photos are drawn with this model now.
        public var isActive: Bool
        /// A photo finished with this model since it was installed.
        public var drewSinceInstall: Bool
        /// The portrait and landscape packs for this model, when they apply.
        public var shapes: ExtraPhase?

        public init(name: String, phase: PhotoPhase, isActive: Bool, drewSinceInstall: Bool, shapes: ExtraPhase? = nil) {
            self.name = name
            self.phase = phase
            self.isActive = isActive
            self.drewSinceInstall = drewSinceInstall
            self.shapes = shapes
        }
    }

    public static func photoSteps(_ input: PhotoInput) -> [Step] {
        let name = input.name
        var steps: [Step] = []
        let pastDownload: Bool
        switch input.phase {
        case .waiting, .preparing, .installed: pastDownload = true
        default: pastDownload = false
        }

        switch input.phase {
        case .available:
            steps.append(Step(id: "download", title: "Download \(name)",
                              detail: "Downloading is light. Photos keep using the current model the whole time.",
                              mark: .now, action: .download))
        case .downloading(let fraction, let detail):
            let percent = Int((min(1, max(0, fraction)) * 100).rounded())
            steps.append(Step(id: "download", title: "Download \(name)",
                              detail: (detail ?? "\(percent)%") + ". You can leave this screen; it keeps going.",
                              mark: .now, action: .stop))
        case .failed(let why):
            steps.append(Step(id: "download", title: "Download \(name)",
                              detail: why + " Try again keeps every file that already passed its check.",
                              mark: .failed, action: .retry))
        case .waiting, .preparing, .installed:
            steps.append(Step(id: "download", title: "Download \(name)", detail: "Downloaded.", mark: .done))
        }

        steps.append(Step(id: "checksum", title: "Every file checked",
                          detail: pastDownload
                            ? "Each file matched its SHA-256 from the release."
                            : "Each file is checked against its SHA-256 as it finishes; a bad one is fetched again.",
                          mark: pastDownload ? .done : .todo))

        switch input.phase {
        case .waiting(let why):
            steps.append(Step(id: "prepare", title: "Prepared for this phone",
                              detail: why + ". This is the heavy step. Prepare now skips the charger wait, but never runs on a hot phone.",
                              mark: .waiting, action: .prepareNow))
        case .preparing(let what):
            steps.append(Step(id: "prepare", title: "Prepared for this phone",
                              detail: (what ?? "Preparing the model for this phone") + " Photos keep using the current model until it's done.",
                              mark: .now))
        case .installed:
            steps.append(Step(id: "prepare", title: "Prepared for this phone", detail: "Prepared.", mark: .done))
        default:
            steps.append(Step(id: "prepare", title: "Prepared for this phone",
                              detail: "Compiles the model for this phone after the download, while charging and cool.", mark: .todo))
        }

        let installed = input.phase == .installed
        if installed && input.isActive {
            steps.append(Step(id: "switch", title: "Switched in",
                              detail: "Photos now use \(name). The model it replaced stays for Switch back until you remove it.",
                              mark: .done))
        } else if installed {
            steps.append(Step(id: "switch", title: "Switched in",
                              detail: "\(name) is on the phone but photos use another model. Pick it on the Photo model card.",
                              mark: .now))
        } else {
            steps.append(Step(id: "switch", title: "Switched in",
                              detail: "Happens on its own once it's prepared, after any photo that's still drawing.", mark: .todo))
        }

        if installed && input.isActive && input.drewSinceInstall {
            steps.append(Step(id: "test", title: "First photo works", detail: "A photo finished with \(name). You're all set.", mark: .done))
        } else if installed && input.isActive {
            steps.append(Step(id: "test", title: "First photo works",
                              detail: "Ask her for a photo when it suits you. That first photo does the one-time warm-up (about 5–7 minutes); nothing is drawn just to test it.",
                              mark: .now, action: .gotIt))
        } else {
            steps.append(Step(id: "test", title: "First photo works",
                              detail: "Checked when the first photo with \(name) finishes.", mark: .todo))
        }

        if let shapes = input.shapes {
            let mark: Mark
            let detail: String
            switch shapes {
            case .ready:
                mark = .done; detail = "Portrait and landscape photos are ready for \(name)."
            case .working:
                mark = .now; detail = "Downloading and preparing the portrait and landscape packs."
            case .failed:
                mark = .failed; detail = "The packs didn't come down. Photos stay square; \(Where.herCamera) can try again."
            case .missing:
                mark = installed ? .waiting : .todo
                detail = "They come down on their own after the switch. Until then photos are square."
            }
            steps.append(Step(id: "shapes", title: "Portrait and landscape (optional)", detail: detail, mark: mark, optional: true))
        }
        return steps
    }
}
