import Foundation
import SwiftData
import UIKit
import HopeCore

/// Comics made in the background: one story prompt becomes an outline, a script page by page, a
/// cover and every panel, drawn one at a time with the locked comic look. Works on the saved Comic
/// directly, so it keeps going when he leaves the editor, and shows progress per comic.
@MainActor
@Observable
final class ComicJobs {
    static let shared = ComicJobs()

    struct Progress: Equatable {
        var phase: String
        /// 0...1 over the whole comic.
        var fraction: Double
        /// The page being worked on (0 = cover), when drawing.
        var page: Int?
    }

    private(set) var progress: [UUID: Progress] = [:] {
        // The system's progress UI follows the comic when he leaves the app.
        didSet {
            for (id, step) in progress where oldValue[id] != step {
                BackgroundRender.shared.progress(job: id, fraction: step.fraction)
                gate.touch(id)
                if tasks[id] != nil { JobCenter.shared.progress(id, step.fraction, detail: step.phase) }
                // The overnight trail: each new step, so a Hope closed part-way can say where (not the
                // "· checking it" sub-steps of a panel).
                if tasks[id] != nil, !step.phase.contains(" · ") { ComicRunTrace.step(id, step.phase) }
            }
        }
    }
    /// Which job is running for each comic, and whether it has stalled (see ComicJobGate).
    private var gate = ComicJobGate()
    private static var firstResume = true
    /// Why the last request for a comic didn't (fully) work, shown on the comic until the next one.
    private(set) var problems: [UUID: String] = [:]
    /// Set when the problem is a model that isn't on the phone (the comic screen offers the download).
    private(set) var needs: [UUID: ComicNext.Need] = [:]
    /// Comics stopped because the background time ran out; they pick up when he's back.
    private var backgroundStopped: Set<UUID> = []
    /// The panel being drawn right now, if any.
    private(set) var drawingPanel: UUID?
    /// Bumped whenever a comic's pages change, so an open editor reloads them.
    private(set) var revision: [UUID: Int] = [:]
    private var tasks: [UUID: Task<Void, Never>] = [:]

    /// Running and still making progress. A stalled job doesn't count: a new request replaces it.
    /// Any comic working now (for the chat's small background indicator).
    var anyRunning: Bool { tasks.keys.contains { !gate.isStalled($0) } }
    func isRunning(_ comic: Comic) -> Bool { tasks[comic.id] != nil && !gate.isStalled(comic.id) }
    func isStalled(_ comic: Comic) -> Bool { tasks[comic.id] != nil && gate.isStalled(comic.id) }

    func stop(_ comic: Comic) {
        tasks[comic.id]?.cancel()
    }

    /// The comic is being deleted: its job stops, its waiting background run and its status lines go,
    /// and any redrawn panel still waiting for Keep is thrown away with its file.
    func forget(_ comic: Comic) {
        let id = comic.id
        tasks[id]?.cancel()
        progress[id] = nil
        problems[id] = nil
        needs[id] = nil
        revision[id] = nil
        backgroundStopped.remove(id)
        BackgroundRender.updateQueue { $0.remove(id) }
        for panel in comic.pages.flatMap(\.panels) { discardCandidate(panelID: panel.id) }
    }

    /// Release picture model (build 33): every comic job except the picture he is making is told to stop.
    func stopAll(except livePhoto: UUID? = nil) {
        for (id, task) in tasks where PictureEngineWait.releaseCancels(job: id, livePhoto: livePhoto) {
            task.cancel()
        }
    }

    /// Time the app spends suspended isn't counted as a stall.
    private var leftAt: Date?
    func appLeft() { leftAt = Date() }
    func appBack() {
        if let leftAt { gate.skip(Date().timeIntervalSince(leftAt)) }
        leftAt = nil
    }

    private func report(_ comic: Comic, _ text: String?, need: ComicNext.Need? = nil) {
        problems[comic.id] = text
        needs[comic.id] = need
    }

    private func bump(_ comic: Comic) { revision[comic.id, default: 0] += 1 }

    /// Starts a job for the comic. One that is still making progress is left alone (and he's told);
    /// one that stalled or was stopped by the background time is cancelled and replaced, so a new
    /// request never does nothing.
    @discardableResult
    private func run(_ comic: Comic, _ work: @escaping @MainActor () async -> Void) -> Bool {
        let id = comic.id
        switch gate.decide(id) {
        case .busy:
            report(comic, "She's still working on this comic: \(progress[id]?.phase ?? "one moment").")
            return false
        case .replace:
            tasks[id]?.cancel()
            tasks[id] = nil
            backgroundStopped.remove(id)
            BackgroundRender.shared.end(job: id, produced: false, keepQueued: false)
        case .start:
            if tasks[id] != nil { tasks[id]?.cancel(); tasks[id] = nil }
        }
        report(comic, nil)
        let token = gate.start(id)
        progress[id] = Progress(phase: "Starting…", fraction: 0.01)
        // Keeps going when he leaves the app (iOS 26 continued processing with a discreet system
        // banner, or the short time); stopped cleanly if the time runs out. No ready notice.
        BackgroundRender.shared.begin(job: id, work: .comic, seed: nil) { [weak self] in
            self?.backgroundStopped.insert(id)
            self?.gate.markStopped(id)
            self?.tasks[id]?.cancel()
        }
        // On the Jobs screen (t138u): cancel, pause and his order apply to its steps.
        JobCenter.shared.track(id, kind: comic.isNightly ? .nightly : .comic, title: comic.title,
                               cancel: { [weak self] in self?.tasks[id]?.cancel() })
        tasks[id] = Task { @MainActor [weak self] in
            await JobCenter.$current.withValue(id) { await work() }
            // A job replaced after it stalled ends quietly: the new one owns the comic now.
            guard let self, self.gate.finish(id, token: token) else { return }
            let stopped = self.backgroundStopped.remove(id) != nil
            let produced = !stopped && !Task.isCancelled
            if stopped {
                JobCenter.shared.setAside(id, detail: NightMode.leftAppNote)
            } else if Task.isCancelled {
                JobCenter.shared.finish(id, .cancelled, reason: "Stopped.")
            } else if let problem = self.problems[id] {
                JobCenter.shared.finish(id, .failed, reason: problem)
            } else {
                JobCenter.shared.finish(id, .done)
            }
            ComicRunTrace.ended(id, stopped ? "set aside when the background time ran out"
                                : Task.isCancelled ? "stopped" : (self.problems[id].map { "ended: \($0)" } ?? "finished"))
            BackgroundRender.shared.end(job: id, produced: produced, keepQueued: stopped)
            self.tasks[id] = nil
            self.progress[id] = stopped ? Progress(phase: NightMode.leftAppNote, fraction: 0) : nil
            NightlyComicScheduler.shared.jobEnded(id: id, produced: produced, stopped: stopped)
            TonightComics.jobEnded(comic)
            // Overnight, the next comic starts only now, one at a time.
            if !stopped { NightlyComicScheduler.shared.comicJobEnded() }
        }
        return true
    }

    /// He's back: comics stopped in the background (or left from the app being closed) draw the
    /// cover and panels they're missing. Pages already drawn are kept.
    func resumeQueued(_ jobs: [PendingRenders.Job], chat: ChatController, context: ModelContext, modelStore: ModelStore,
                      settings: AppSettings) {
        // Fresh launch: comics left in the queue (a draw that hung or the app closed part-way) are not
        // started again on their own, so a stuck job can't come back and hold the picture model. They
        // show as unfinished, with Write the missing pages and Draw.
        if Self.firstResume {
            Self.firstResume = false
            for job in jobs where job.kind == .comic {
                BackgroundRender.updateQueue { $0.remove(job.messageID) }
                progress[job.messageID] = nil
            }
            return
        }
        // A "Paused" line left from a job that isn't running any more.
        for id in progress.keys where tasks[id] == nil && !jobs.contains(where: { $0.messageID == id }) { progress[id] = nil }
        for job in jobs where job.kind == .comic && !isRunning(comicID: job.messageID) {
            let id = job.messageID
            var fetch = FetchDescriptor<Comic>(predicate: #Predicate { $0.id == id })
            fetch.fetchLimit = 1
            guard let comic = try? context.fetch(fetch).first else {
                BackgroundRender.updateQueue { $0.remove(id) }
                continue
            }
            progress[id] = nil
            // Writing stopped part-way: write the missing pages (then draw); otherwise just draw.
            switch ComicNext.action(pages: comic.pages, coverDrawn: comic.coverFileName != nil) {
            case .write:
                writeMissing(comic, herName: Relationship.current(in: context).profile.herName, chat: chat,
                             context: context, modelStore: modelStore, settings: settings)
            case .draw:
                drawAll(comic, chat: chat, context: context, modelStore: modelStore)
            case .nothing:
                BackgroundRender.updateQueue { $0.remove(id) }
            }
        }
    }

    func isRunning(comicID: UUID) -> Bool { tasks[comicID] != nil && !gate.isStalled(comicID) }

    /// One prompt to a whole comic: outline (title, cast, pages), script, cover, panels.
    func makeFromPrompt(_ comic: Comic, prompt: String, pageCount: Int, herName: String,
                        chat: ChatController, context: ModelContext, modelStore: ModelStore, settings: AppSettings,
                        maxPanelsPerPage: Int = 6) {
        run(comic) { [weak self] in
            guard let self else { return }
            let id = comic.id
            // Step 1: the storyline, one beat per page, written from his short idea (two replies when
            // the comic is long, so each fits the model's reply).
            self.progress[id] = Progress(phase: "Developing the storyline…", fraction: 0.005)
            var parts: [Comics.Storyline] = []
            for range in Comics.storylineRanges(pageCount: pageCount) {
                guard let reply = await self.studioText(
                    chat, Comics.storylineInstruction(prompt: prompt, pageCount: pageCount, herName: herName, range: range,
                                                      soFar: Comics.joinStoryline(parts)),
                    maxTokens: Comics.storylineTokens(beats: range.count), context: context, modelStore: modelStore,
                    settings: settings, comic: comic) else { return }
                parts.append(Comics.parseStoryline(reply, range: range))
            }
            var storyline: Comics.Storyline? = Comics.joinStoryline(parts)
            if storyline?.isEmpty == true { storyline = nil } // the reply wasn't in the form: plan from the idea alone, as before
            if let plan = storyline, Comics.mentionsMinor([plan.line] + plan.beats) {
                self.progress[id] = nil
                comic.premise = prompt
                try? context.save()
                return
            }
            if let plan = storyline {
                comic.storyline = plan.text
                try? context.save()
            }
            // Step 2: the outline (title, cast, panels per page) follows the storyline.
            self.progress[id] = Progress(phase: "Planning the story…", fraction: 0.01)
            guard let outlineText = await self.studioText(chat, Comics.outlineInstruction(prompt: prompt, pageCount: pageCount, herName: herName, storyline: storyline),
                                                          maxTokens: Comics.outlineTokens(pageCount: pageCount, withStoryline: storyline != nil),
                                                          context: context, modelStore: modelStore, settings: settings, comic: comic) else { return }
            var outline = Comics.parseOutline(outlineText, pageCount: pageCount, maxPanelsPerPage: maxPanelsPerPage)
            outline.cast = outline.cast.filter { !Comics.mentionsMinor([$0.name, $0.look]) }
            for i in outline.cast.indices { outline.cast[i].seed = Int(UInt32.random(in: 1...UInt32.max)) }
            guard !Comics.mentionsMinor([outline.title] + outline.pages.map(\.summary)) else {
                self.progress[id] = nil
                comic.premise = prompt
                try? context.save()
                return
            }
            comic.title = outline.title.isEmpty ? (comic.title.isEmpty ? "Untitled" : comic.title) : outline.title
            comic.premise = prompt
            comic.storyPrompt = prompt
            comic.others = outline.cast
            comic.pages = outline.pages.map { Comics.Page(layout: Comics.layout(panels: $0.panels)) }
            try? context.save()
            self.bump(comic)

            // The script, one page at a time; each page knows the outline line and what came before.
            // Each page is written against its storyline beat (the outline's own summary only when there is none).
            let summaries: [String] = outline.pages.enumerated().map { i, page in
                let beat = storyline?.beat(at: i) ?? ""
                return beat.isEmpty ? page.summary : beat
            }
            await self.writePages(comic, Array(outline.pages.indices), prompt: prompt, summaries: summaries, storyline: storyline,
                                  herName: herName, chat: chat, context: context, modelStore: modelStore, settings: settings)
            if Task.isCancelled || self.backgroundStopped.contains(comic.id) { return }
            await self.drawEverything(comic, summary: (summaries.first ?? "").isEmpty ? prompt : summaries[0], chat: chat, context: context, modelStore: modelStore)
        }
    }

    /// Writes every page that has a panel without text (a reply that was cut off, failed or came
    /// back in another form), then draws what's missing.
    func writeMissing(_ comic: Comic, herName: String, chat: ChatController, context: ModelContext,
                      modelStore: ModelStore, settings: AppSettings) {
        let action = ComicNext.action(pages: comic.pages, coverDrawn: comic.coverFileName != nil)
        if action == .nothing {
            report(comic, Comics.unwrittenPages(comic.pages).isEmpty ? "Every page is already written and drawn." : nil)
            return
        }
        // Writing needs only her chat model (not the draft or the shape packs).
        if let need = ComicNext.missing(for: .write, chatReady: modelStore.chatReady, pictureReady: true),
           action == .write {
            report(comic, ComicNext.message(need), need: need)
            return
        }
        if action == .draw {
            drawAll(comic, chat: chat, context: context, modelStore: modelStore)
            return
        }
        run(comic) { [weak self] in
            guard let self else { return }
            let prompt = comic.storyPrompt.flatMap { $0.isEmpty ? nil : $0 } ?? comic.premise
            // The saved storyline keeps a page that is written again on its beat.
            let storyline = comic.storyline.map { Comics.parseSavedStoryline($0, pageCount: comic.pages.count) }
            await self.writePages(comic, Comics.unwrittenPages(comic.pages), prompt: prompt, summaries: [], storyline: storyline,
                                  herName: herName, chat: chat, context: context, modelStore: modelStore, settings: settings)
            if Task.isCancelled || self.backgroundStopped.contains(comic.id) { return }
            let left = Comics.unwrittenPages(comic.pages)
            if !left.isEmpty {
                let reason = comic.pages.flatMap(\.panels).compactMap(\.note).first { $0.hasPrefix("She couldn't write") }
                self.report(comic, "Page\(left.count == 1 ? "" : "s") \(left.map { String($0 + 1) }.joined(separator: ", ")) still couldn't be written."
                            + (reason.map { " " + $0 } ?? ""))
                return
            }
            guard modelStore.imageState == .ready else {
                self.report(comic, ComicNext.message(.pictureModel), need: .pictureModel)
                return
            }
            await self.drawEverything(comic, summary: comic.premise, chat: chat, context: context, modelStore: modelStore)
        }
    }

    /// Every page listed gets its text: each panel is asked for, placed by its number, and asked
    /// for again if left out. A panel that still can't be written says so (never a silent blank),
    /// and the next page is still written.
    private func writePages(_ comic: Comic, _ indices: [Int], prompt: String, summaries: [String], storyline: Comics.Storyline? = nil, herName: String,
                            chat: ChatController, context: ModelContext, modelStore: ModelStore, settings: AppSettings) async {
        let id = comic.id
        var story = ""
        for (n, index) in indices.enumerated() where index < comic.pages.count {
            if Task.isCancelled { return }
            if await self.shouldStopForPhone(comic) { self.backgroundStopped.insert(comic.id); return }
            progress[id] = Progress(phase: "Writing page \(index + 1) of \(comic.pages.count)…",
                                    fraction: 0.02 + 0.13 * Double(n) / Double(max(1, indices.count)))
            let beat = storyline?.beat(at: index) ?? ""
            let summary = !beat.isEmpty ? beat : (index < summaries.count ? summaries[index] : "")
            let pagePremise = summary.isEmpty ? prompt : prompt + ". This page: " + summary
            let panelCount = comic.pages[index].layout.panelCount
            // The camera of the panel just before this page, so the page doesn't open on the same shot.
            let lastShot = Self.lastShot(before: index, in: comic.pages, others: comic.others, herName: herName)
            let base = Comics.scriptInstruction(premise: pagePremise, herName: herName, others: comic.others,
                                                page: index + 1, pageCount: comic.pages.count,
                                                panelCount: panelCount, story: story, lastShot: lastShot, storyline: storyline)
            var attempt = 0
            let result = await Comics.writePage(panelCount: panelCount, isCancelled: { Task.isCancelled }) { missing in
                attempt += 1
                if attempt > 1 {
                    self.progress[id] = Progress(phase: "Writing page \(index + 1) again (try \(attempt) of 3)…",
                                                 fraction: 0.02 + 0.13 * Double(n) / Double(max(1, indices.count)))
                }
                var waited = 0
                while chat.isBusy {
                    if Task.isCancelled { throw CancellationError() }
                    waited += 2
                    if waited > 90 { throw ChatController.StudioBusy() }
                    self.progress[id] = Progress(phase: "Page \(index + 1): waiting for her to finish in the chat…",
                                                 fraction: 0.02 + 0.13 * Double(n) / Double(max(1, indices.count)))
                    try await Task.sleep(for: .seconds(2))
                }
                let instruction = missing.map { Comics.missingPanelsInstruction(base, missing: $0) } ?? base
                return try await chat.studioText(instruction: instruction, maxTokens: Comics.scriptTokens(panelCount: panelCount),
                                                 context: context, modelStore: modelStore, settings: settings)
            }
            if Task.isCancelled { return }
            var written = result.panels
            for i in written.indices where Comics.mentionsMinor(written[i]) {
                written[i] = Comics.Panel()
                written[i].note = "That panel was left out: everyone has to be an adult."
            }
            for i in result.missing where i < written.count { written[i].note = Comics.unwrittenNote(result.error) }
            var pages = comic.pages
            for i in pages[index].panels.indices where i < written.count {
                let old = pages[index].panels[i]
                written[i].id = old.id
                // Keep a drawn picture only if the scene didn't change.
                if old.scene == written[i].scene { written[i].fileName = old.fileName; written[i].seed = old.seed }
                else if let name = old.fileName { try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: name)) }
                pages[index].panels[i] = written[i]
            }
            comic.pages = pages
            try? context.save()
            bump(comic)
            story = [story, Comics.storyLine(written)].filter { !$0.isEmpty }.joined(separator: "; ")
            if story.count > 600 { story = String(story.suffix(600)) }
        }
    }

    /// Draws the cover (if missing) and every panel that has a scene and no picture.
    func drawAll(_ comic: Comic, chat: ChatController, context: ModelContext, modelStore: ModelStore) {
        guard modelStore.imageState == .ready else {
            report(comic, ComicNext.message(.pictureModel), need: .pictureModel)
            return
        }
        run(comic) { [weak self] in
            await self?.drawEverything(comic, summary: comic.premise, chat: chat, context: context, modelStore: modelStore)
        }
    }

    /// Redraws one panel (a new seed when `newSeed`, else its own).
    func drawPanel(_ comic: Comic, panelID: UUID, newSeed: Bool, chat: ChatController, context: ModelContext, modelStore: ModelStore) {
        run(comic) { [weak self] in
            guard let self else { return }
            self.progress[comic.id] = Progress(phase: "Drawing the panel…", fraction: 0)
            await self.drawOne(comic, panelID: panelID, newSeed: newSeed, chat: chat, context: context, modelStore: modelStore)
        }
    }

    // MARK: One panel, full screen: Retry and Change, kept only when he says so

    /// A new picture for a panel, waiting for Keep new or Keep old. The panel keeps its old one until then.
    struct Candidate: Equatable {
        var fileName: String
        var seed: Int
        /// His change, merged into the panel's scene when he keeps it.
        var edit: String
    }
    private(set) var candidates: [UUID: Candidate] = [:]
    /// Why the last Retry/Change for a panel didn't come out.
    private(set) var panelProblems: [UUID: String] = [:]

    /// Retry (new seed, same prompt) or Change (his words lead the prompt, same seed so it stays close).
    func previewPanel(_ comic: Comic, panelID: UUID, edit: String, chat: ChatController, context: ModelContext, modelStore: ModelStore) {
        let edit = edit.trimmingCharacters(in: .whitespacesAndNewlines)
        panelProblems[panelID] = nil
        guard !Comics.mentionsMinor([edit]) else {
            panelProblems[panelID] = "She can't draw that. Everyone has to be an adult."
            return
        }
        guard modelStore.imageState == .ready else {
            panelProblems[panelID] = ComicNext.message(.pictureModel)
            return
        }
        run(comic) { [weak self] in
            guard let self, let (p, i) = Self.locate(panelID, in: comic.pages) else { return }
            var panel = comic.pages[p].panels[i]
            panel.scene = Comics.editedScene(panel.scene, edit: edit)
            let seed: UInt32 = edit.isEmpty ? UInt32.random(in: 1...UInt32.max)
                : (panel.seed.map { UInt32(truncatingIfNeeded: $0) } ?? UInt32.random(in: 1...UInt32.max))
            self.progress[comic.id] = Progress(phase: edit.isEmpty ? "Drawing panel \(i + 1) again…" : "Drawing panel \(i + 1) with your change…",
                                               fraction: 0, page: p + 1)
            self.drawingPanel = panelID
            defer { self.drawingPanel = nil }
            do {
                // His change leads the row's action too (he keeps or drops the result himself; no judge here).
                var row = Self.direction(for: panelID, in: comic.pages, others: comic.others,
                                         herName: Relationship.current(in: context).profile.herName).row
                if !edit.isEmpty { row.action = Comics.editedScene(row.action, edit: DirectorSheet.gendered(edit, others: comic.others, herName: "")) }
                let (image, used) = try await self.picture(chat, scene: Comics.panelScene(panel, others: comic.others),
                                                           request: panel.framing.keywords, seed: seed,
                                                           shape: Self.panelShape(comic.pages[p], index: i), director: row,
                                                           context: context, modelStore: modelStore)
                guard let name = Self.write(image) else { throw ImageEngine.ImageError.noImage }
                if let old = self.candidates[panelID] { try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: old.fileName)) }
                self.candidates[panelID] = Candidate(fileName: name, seed: Int(used), edit: edit)
            } catch is CancellationError {
            } catch {
                self.panelProblems[panelID] = "It didn't come out: \(error.localizedDescription)"
            }
        }
    }

    /// Keep new: the panel takes the new picture (and his change joins its scene); the old one is removed.
    func keepCandidate(_ comic: Comic, panelID: UUID, context: ModelContext) {
        guard let candidate = candidates.removeValue(forKey: panelID) else { return }
        var pages = comic.pages
        guard let (p, i) = Self.locate(panelID, in: pages) else {
            try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: candidate.fileName))
            return
        }
        if let old = pages[p].panels[i].fileName { try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: old)) }
        pages[p].panels[i].fileName = candidate.fileName
        pages[p].panels[i].seed = candidate.seed
        pages[p].panels[i].note = nil
        let oldScene = pages[p].panels[i].scene
        pages[p].panels[i].scene = Comics.editedScene(oldScene, edit: candidate.edit)
        // His change carries into the panel's director fields too, so they still apply to the new scene.
        if var direction = pages[p].panels[i].direction?.current(for: oldScene), !candidate.edit.isEmpty {
            direction.action = Comics.editedScene(direction.action, edit: candidate.edit)
            direction.writtenFor = pages[p].panels[i].scene
            pages[p].panels[i].direction = direction
        }
        comic.pages = pages
        try? context.save()
        bump(comic)
    }

    /// Keep old: the new picture is thrown away.
    func discardCandidate(panelID: UUID) {
        guard let candidate = candidates.removeValue(forKey: panelID) else { return }
        try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: candidate.fileName))
    }

    func toggleHeart(_ comic: Comic, panelID: UUID, context: ModelContext) {
        var pages = comic.pages
        guard let (p, i) = Self.locate(panelID, in: pages) else { return }
        pages[p].panels[i].hearted = !pages[p].panels[i].isHearted
        comic.pages = pages
        try? context.save()
        bump(comic)
    }

    func redrawCover(_ comic: Comic, chat: ChatController, context: ModelContext, modelStore: ModelStore) {
        run(comic) { [weak self] in
            guard let self else { return }
            self.progress[comic.id] = Progress(phase: "Drawing the cover…", fraction: 0, page: 0)
            await self.drawCover(comic, summary: comic.premise, newSeed: true, chat: chat, context: context, modelStore: modelStore)
        }
    }

    // MARK: Work

    private func studioText(_ chat: ChatController, _ instruction: String, maxTokens: Int, context: ModelContext,
                            modelStore: ModelStore, settings: AppSettings, comic: Comic) async -> String? {
        // Waits while the chat is busy (his messages come first).
        while chat.isBusy {
            if Task.isCancelled { return nil }
            try? await Task.sleep(for: .seconds(2))
        }
        do {
            return try await chat.studioText(instruction: instruction, maxTokens: maxTokens, context: context, modelStore: modelStore, settings: settings)
        } catch {
            progress[comic.id] = Progress(phase: error.localizedDescription, fraction: 0)
            try? await Task.sleep(for: .seconds(3))
            return nil
        }
    }

    private func drawEverything(_ comic: Comic, summary: String, chat: ChatController, context: ModelContext, modelStore: ModelStore) async {
        let id = comic.id
        let missing = comic.pages.enumerated().flatMap { page, item in
            item.panels.filter { $0.fileName == nil && !$0.scene.isEmpty }.map { (page, $0.id) }
        }
        let total = Double(missing.count + (comic.coverFileName == nil ? 1 : 0))
        var done = 0.0
        if comic.coverFileName == nil {
            if await shouldStopForPhone(comic) { backgroundStopped.insert(comic.id); return }
            progress[id] = Progress(phase: "Drawing the cover…", fraction: 0.15, page: 0)
            await drawCover(comic, summary: summary, newSeed: false, chat: chat, context: context, modelStore: modelStore)
            done += 1
        }
        for (n, item) in missing.enumerated() {
            if Task.isCancelled { return }
            if await shouldStopForPhone(comic) { backgroundStopped.insert(comic.id); return }
            let panelsOnPage = comic.pages[item.0].panels.count
            let indexOnPage = (comic.pages[item.0].panels.firstIndex { $0.id == item.1 } ?? 0) + 1
            progress[id] = Progress(phase: "Page \(item.0 + 1) of \(comic.pages.count): panel \(indexOnPage) of \(panelsOnPage) (\(n + 1) of \(missing.count))",
                                    fraction: 0.15 + 0.85 * done / max(1, total), page: item.0 + 1)
            await drawOne(comic, panelID: item.1, newSeed: false, chat: chat, context: context, modelStore: modelStore)
            done += 1
        }
    }

    private func picture(_ chat: ChatController, scene: String, request: String, seed: UInt32?, shape: ImageShape,
                         director: DirectorRow? = nil, context: ModelContext,
                         modelStore: ModelStore) async throws -> (CGImage, UInt32) {
        while chat.isBusy {
            try Task.checkCancellation()
            try await Task.sleep(for: .seconds(2))
        }
        // Drawn at the shape closest to its frame (portrait or landscape when the comic model's packs are in).
        return try await chat.studioPicture(scene: scene, request: request, seed: seed, comic: true, shape: shape, director: director,
                                            context: context, modelStore: modelStore)
    }

    // MARK: The director sheet and the comic judge

    struct PanelDiscarded: LocalizedError {
        var errorDescription: String? { "That panel was thrown away: everyone in it has to be an adult. Tap Draw to try again." }
    }

    /// The director row for a panel, worked out over the panels before it in reading order (so it
    /// never repeats the previous panel's shot), and the previous panel's picture, if drawn.
    static func direction(for panelID: UUID, in pages: [Comics.Page], others: [Comics.Character],
                          herName: String) -> (row: DirectorRow, previousFile: String?) {
        let all = pages.flatMap(\.panels)
        guard let index = all.firstIndex(where: { $0.id == panelID }) else {
            return (DirectorRow(), nil)
        }
        let rows = DirectorSheet.panelRows(Array(all[...index]), others: others, herName: herName, hisLook: ChatController.hisLook)
        let previous = index > 0 ? all[index - 1].fileName : nil
        return (rows.last ?? DirectorRow(), previous)
    }

    /// "full body, eye level" for the last written panel before page `index`, or "".
    static func lastShot(before index: Int, in pages: [Comics.Page], others: [Comics.Character], herName: String) -> String {
        let earlier = pages.prefix(index).flatMap(\.panels).filter { !$0.scene.isEmpty }
        guard let last = DirectorSheet.panelRows(earlier, others: others, herName: herName).last else { return "" }
        return "\(last.camera.shot.label), \(last.camera.angle.label)"
    }

    /// Draws a panel from its row, then the comic judge looks at it. A miss is drawn once more (new
    /// seed, the failing part earlier in its tags) and the better of the two is kept; a picture that
    /// may show anyone under 18 is thrown away. Without the vision model the picture is kept as drawn.
    private func drawJudged(_ chat: ChatController, comic: Comic, scene: String, request: String, row: DirectorRow,
                            previous: String?, seed: UInt32?, shape: ImageShape, context: ModelContext,
                            modelStore: ModelStore) async throws -> (fileName: String, seed: UInt32)? {
        func remove(_ name: String) { try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: name)) }
        func note(_ text: String) {
            if var step = progress[comic.id] {
                step.phase = text
                progress[comic.id] = step
            }
        }
        let phase = progress[comic.id]?.phase ?? ""
        let (image, used) = try await picture(chat, scene: scene, request: request, seed: seed, shape: shape, director: row,
                                              context: context, modelStore: modelStore)
        guard let first = Self.write(image) else { return nil }
        guard modelStore.visionURLs != nil else { return (first, used) }
        note(phase + " · checking it")
        let verdict = await chat.studioJudge(first, previous: previous, modelStore: modelStore).flatMap { ComicJudge.parse($0, row: row) }
        switch ComicJudge.decide(verdict, row: row, attempt: 0) {
        case .keep:
            return (first, used)
        case .discard:
            remove(first)
            throw PanelDiscarded()
        case .redraw(let better):
            note(phase + " · drawing it again")
            do {
                let (again, againSeed) = try await picture(chat, scene: scene, request: request, seed: UInt32.random(in: 1...UInt32.max),
                                                           shape: shape, director: better, context: context, modelStore: modelStore)
                guard let second = Self.write(again) else { return (first, used) }
                note(phase + " · checking it again")
                let secondVerdict = await chat.studioJudge(second, previous: previous, modelStore: modelStore)
                    .flatMap { ComicJudge.parse($0, row: better) }
                if ComicJudge.decide(secondVerdict, row: better, attempt: 1) == .discard {
                    remove(second)
                    return (first, used)
                }
                if ComicJudge.keepRedraw(first: verdict, redraw: secondVerdict) {
                    remove(first)
                    return (second, againSeed)
                }
                remove(second)
                return (first, used)
            } catch is CancellationError {
                // Stopped during the redraw: the first picture stays.
                return (first, used)
            }
        }
    }

    private func drawCover(_ comic: Comic, summary: String, newSeed: Bool, chat: ChatController, context: ModelContext, modelStore: ModelStore) async {
        let scene = Comics.coverScene(title: comic.title, summary: summary)
        guard !Comics.mentionsMinor([scene, comic.title]) else { return }
        do {
            let (image, _) = try await picture(chat, scene: scene, request: ImagePrompt.Framing.fullBody.keywords,
                                               seed: newSeed ? UInt32.random(in: 1...UInt32.max) : nil,
                                               shape: Comics.coverShape(available: ImageShape.allCases),
                                               director: DirectorSheet.coverRow(scene: scene, others: comic.others),
                                               context: context, modelStore: modelStore)
            guard let name = Self.write(image) else { return }
            if let old = comic.coverFileName { try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: old)) }
            comic.coverFileName = name
            try? context.save()
            bump(comic)
        } catch is CancellationError {
        } catch {
            report(comic, "The cover couldn't be drawn: \(error.localizedDescription)")
        }
    }

    static func panelShape(_ page: Comics.Page, index: Int) -> ImageShape {
        let frames = page.layout.frames()
        guard frames.indices.contains(index) else { return .square }
        return Comics.shape(for: frames[index], available: ImageShape.allCases)
    }

    private func drawOne(_ comic: Comic, panelID: UUID, newSeed: Bool, chat: ChatController, context: ModelContext, modelStore: ModelStore) async {
        guard let (p, i) = Self.locate(panelID, in: comic.pages) else { return }
        let panel = comic.pages[p].panels[i]
        let others = comic.others
        var pages = comic.pages
        guard !Comics.mentionsMinor(panel), !Comics.mentionsMinor(others.flatMap { [$0.name, $0.look] }) else {
            pages[p].panels[i].note = "That panel can't be drawn: everyone has to be an adult."
            comic.pages = pages
            try? context.save()
            bump(comic)
            return
        }
        drawingPanel = panelID
        defer { drawingPanel = nil }
        let herName = Relationship.current(in: context).profile.herName
        let seed: UInt32? = newSeed ? UInt32.random(in: 1...UInt32.max)
            : (panel.seed.map { UInt32(truncatingIfNeeded: $0) } ?? Comics.panelSeed(panel, others: others, herName: herName))
        do {
            let (row, previousFile) = Self.direction(for: panelID, in: comic.pages, others: others, herName: herName)
            guard let (name, used) = try await drawJudged(chat, comic: comic, scene: Comics.panelScene(panel, others: others),
                                                          request: panel.framing.keywords, row: row, previous: previousFile, seed: seed,
                                                          shape: Self.panelShape(comic.pages[p], index: i),
                                                          context: context, modelStore: modelStore) else { return }
            pages = comic.pages
            guard let (p2, i2) = Self.locate(panelID, in: pages) else {
                try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: name))
                return
            }
            if let old = pages[p2].panels[i2].fileName {
                try? FileManager.default.removeItem(at: Storage.imagesDirectory.appending(path: old))
            }
            pages[p2].panels[i2].fileName = name
            pages[p2].panels[i2].seed = Int(used)
            pages[p2].panels[i2].note = nil
        } catch is CancellationError {
            return
        } catch {
            pages = comic.pages
            if let (p2, i2) = Self.locate(panelID, in: pages) { pages[p2].panels[i2].note = error.localizedDescription }
        }
        comic.pages = pages
        try? context.save()
        bump(comic)
    }

    /// Overnight comics pause when the phone is unplugged or too warm, then pick up or stop cleanly
    /// so the next background window can continue without restarting finished pages.
    private func shouldStopForPhone(_ comic: Comic) async -> Bool {
        guard comic.isNightly else { return false }
        var unplugged: Date?
        while let reason = NightlyComicScheduler.shared.pauseReason() {
            if Task.isCancelled { return true }
            let night = NightModeController.shared.isActive
            progress[comic.id] = Progress(phase: reason == .tooHot
                                          ? "Paused: the phone is too warm. It picks up when it cools down."
                                          : night ? "Paused: the battery is low. Plug the phone in to keep going."
                                          : "Paused: plug the phone in to keep going.",
                                          fraction: progress[comic.id]?.fraction ?? 0)
            // In night mode Hope stays in front, so a low battery waits for the charger instead of stopping.
            if reason == .noCharger, !night {
                if unplugged == nil { unplugged = Date() }
                if let unplugged, Date().timeIntervalSince(unplugged) > 120 { return true }
            } else {
                unplugged = nil
            }
            try? await Task.sleep(for: .seconds(15))
        }
        return Task.isCancelled
    }

    static func locate(_ id: UUID, in pages: [Comics.Page]) -> (Int, Int)? {
        for p in pages.indices {
            if let i = pages[p].panels.firstIndex(where: { $0.id == id }) { return (p, i) }
        }
        return nil
    }

    /// Inside the app only, with complete file protection. Drawn overnight with the phone locked, a
    /// complete-protection file can't be made, so it's written the locked way and given complete
    /// protection when he's back (`Storage.writePicture`); before, every panel drawn then was lost.
    static func write(_ image: CGImage) -> String? {
        guard let data = UIImage(cgImage: image).pngData() else { return nil }
        let name = "comic-\(UUID().uuidString).png"
        let url = Storage.imagesDirectory.appending(path: name)
        do {
            try Storage.writePicture(data, to: url)
        } catch {
            EngineLog.add("comic picture couldn't be saved: \(error.localizedDescription)")
            return nil
        }
        return name
    }
}
