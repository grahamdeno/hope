import BackgroundTasks
import Foundation
import Observation
import SwiftData
import UIKit
import HopeCore

/// What he follows (Found > ⋯ > Following: RedGIFs creators and tags, subreddits, Reddit users and
/// gallery pages) and the routine pull of their newest clips and photos into Found (his request). Kept
/// on the phone in UserDefaults: the list, the ids already pulled (so nothing comes twice), today's
/// count per source and the switches. Only names, ids and numbers; no clip or photo is ever stored here.
enum FollowingStore {
    private static let sourcesKey = "followingSources"
    private static let seenKey = "followingSeen"
    private static let countsKey = "followingCounts"
    private static let lastRunKey = "followingLastRun"
    static let autoKey = "followingAuto"
    static let wifiOnlyKey = "followingWiFiOnly"
    static let chargerOnlyKey = "followingChargerOnly"
    static let captionPhotosKey = "followingCaptionPhotos"

    static var sources: [RedGifsFollow.Source] {
        get {
            UserDefaults.standard.data(forKey: sourcesKey)
                .flatMap { try? JSONDecoder().decode([RedGifsFollow.Source].self, from: $0) } ?? []
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: sourcesKey) }
    }

    /// Pull on app open and in the background (on by default once he follows something).
    static var auto: Bool {
        get { UserDefaults.standard.object(forKey: autoKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: autoKey) }
    }

    /// Never Wi-Fi only (Graham, 2026-12-09: no download in Hope waits for Wi-Fi; cellular and Low Data
    /// Mode are allowed). The old saved switch is ignored.
    static var wifiOnly: Bool { false }

    /// Background pulls only while charging (on by default).
    static var chargerOnly: Bool {
        get { UserDefaults.standard.object(forKey: chargerOnlyKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: chargerOnlyKey) }
    }

    /// Each new photo gets the next unused caption from his caption list (his request, on by default).
    static var captionPhotos: Bool {
        get { UserDefaults.standard.object(forKey: captionPhotosKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: captionPhotosKey) }
    }

    static var lastRun: Date? {
        get { UserDefaults.standard.object(forKey: lastRunKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: lastRunKey) }
    }

    static var seen: [String] {
        get { UserDefaults.standard.stringArray(forKey: seenKey) ?? [] }
        set { UserDefaults.standard.set(RedGifsFollow.trimmedSeen(newValue), forKey: seenKey) }
    }

    /// Today's pulls per source id. A new day starts at zero.
    static func pulledToday(_ id: UUID, now: Date = Date()) -> Int {
        counts(now: now)[id.uuidString] ?? 0
    }

    static func addPulled(_ id: UUID, now: Date = Date()) {
        var all = counts(now: now)
        all[id.uuidString, default: 0] += 1
        UserDefaults.standard.set(["day": RedGifsFollow.dayKey(now), "counts": all] as [String: Any], forKey: countsKey)
    }

    private static func counts(now: Date) -> [String: Int] {
        guard let stored = UserDefaults.standard.dictionary(forKey: countsKey),
              stored["day"] as? String == RedGifsFollow.dayKey(now) else { return [:] }
        return stored["counts"] as? [String: Int] ?? [:]
    }
}

/// Checks everything he follows and keeps the new clips (muted) and photos (captioned from his list when
/// that switch is on) in Found, labeled with where they came from. Runs when Hope opens (at most every
/// few hours), from Check now, and in the background when iOS gives time (`BGAppRefreshTask`, and
/// `BGProcessingTask` on the charger). Never on a hot phone or in Low Power Mode unless he taps Check now,
/// never while the phone is locked (Found's files need the phone unlocked); cellular is always allowed.
/// Fetching is in `FoundMediaFetch.RedGifsFollowSession`. No notification, nothing in the chat.
@MainActor
@Observable
final class FollowingSync {
    static let shared = FollowingSync()

    static let refreshID = "com.grahamdeno.hope.following-refresh"
    static let processingID = "com.grahamdeno.hope.following"

    private(set) var running = false
    /// One line about the last check, for the Following page.
    private(set) var status: String?
    private var container: ModelContainer?
    private var registered = false

    struct Summary {
        var saved = 0
        var waitingForWiFi = false
        var skipped: String?
    }

    // MARK: Background

    /// Must run during launch, before the system delivers a task.
    static func register() { shared.registerIfNeeded() }

    private func registerIfNeeded() {
        guard !registered else { return }
        registered = true
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshID, using: nil) { task in
            Task { @MainActor in FollowingSync.shared.handle(task) }
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.processingID, using: nil) { task in
            Task { @MainActor in FollowingSync.shared.handle(task) }
        }
    }

    func attach(container: ModelContainer) {
        self.container = container
        schedule()
    }

    /// Asks iOS for background time: an app refresh in a few hours, and a longer run while charging.
    func schedule() {
        registerIfNeeded()
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.refreshID)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.processingID)
        guard FollowingStore.auto, FollowingStore.sources.contains(where: \.isOn) else { return }
        let begin = Date().addingTimeInterval(RedGifsFollow.minInterval)
        if !FollowingStore.chargerOnly {
            let refresh = BGAppRefreshTaskRequest(identifier: Self.refreshID)
            refresh.earliestBeginDate = begin
            try? BGTaskScheduler.shared.submit(refresh)
        }
        let processing = BGProcessingTaskRequest(identifier: Self.processingID)
        processing.requiresNetworkConnectivity = true
        processing.requiresExternalPower = FollowingStore.chargerOnly
        processing.earliestBeginDate = begin
        // The Simulator refuses these; the check on app open still runs.
        try? BGTaskScheduler.shared.submit(processing)
    }

    private func handle(_ bgTask: BGTask) {
        schedule()
        guard let container else {
            bgTask.setTaskCompleted(success: false)
            return
        }
        let work = Task { @MainActor in
            let summary = await self.check(context: container.mainContext, manual: false)
            return summary.saved
        }
        bgTask.expirationHandler = { work.cancel() }
        Task { @MainActor in
            _ = await work.value
            bgTask.setTaskCompleted(success: true)
        }
    }

    // MARK: Checking

    /// On app open: a routine check when one is due.
    func checkIfDue(context: ModelContext) {
        guard FollowingStore.auto, !running, RedGifsFollow.isDue(lastRun: FollowingStore.lastRun, now: Date()),
              FollowingStore.sources.contains(where: \.isOn) else { return }
        Task { await check(context: context, manual: false) }
    }

    /// Checks every followed source that is on. `manual` (Check now) ignores the timing, heat and
    /// Low Power Mode limits, but not the daily maximums or Wi-Fi only.
    @discardableResult
    func check(context: ModelContext, manual: Bool) async -> Summary {
        var summary = Summary()
        guard !running else { return summary }
        if !manual {
            let thermal = ProcessInfo.processInfo.thermalState
            if thermal == .serious || thermal == .critical { summary.skipped = "the phone is warm"; status = describe(summary); return summary }
            if ProcessInfo.processInfo.isLowPowerModeEnabled { summary.skipped = "Low Power Mode is on"; status = describe(summary); return summary }
            // One heavy job at a time: a routine check waits while she writes a story (his heat request).
            if StoryWriting.isOn { summary.skipped = "she's writing a story"; status = describe(summary); return summary }
        }
        guard UIApplication.shared.isProtectedDataAvailable else {
            summary.skipped = "the phone is locked"
            status = describe(summary)
            return summary
        }
        running = true
        status = "Checking…"
        defer {
            running = false
            schedule()
        }
        let connection = FoundMediaFetch.RedGifsFollowSession(wifiOnly: FollowingStore.wifiOnly)
        var seen = FollowingStore.seen
        var seenSet = Set(seen)
        sourceLoop: for source in FollowingStore.sources where source.isOn {
            if Task.isCancelled { break }
            var lastError: String?
            do {
                let clips = try await connection.list(source)
                let picks = RedGifsFollow.pick(clips, source: source, seen: seenSet,
                                               pulledToday: FollowingStore.pulledToday(source.id), now: Date())
                for clip in picks {
                    if Task.isCancelled { break sourceLoop }
                    if !manual, ProcessInfo.processInfo.thermalState == .serious || ProcessInfo.processInfo.thermalState == .critical {
                        summary.skipped = "the phone got warm"
                        break sourceLoop
                    }
                    seen.append(clip.id)
                    seenSet.insert(clip.id)
                    guard let link = clip.link ?? RedGifsFollow.watchURL(id: clip.id) else { continue }
                    // Already in Found (he saved it himself, or another followed source had it).
                    if FoundLibrary.existing(for: link, in: context) != nil { continue }
                    do {
                        var saved: FoundMediaFetch.Saved
                        if clip.isPhoto {
                            saved = try await connection.savePhoto(clip, referer: source.kind == .page ? URL(string: source.name) : nil)
                            if saved.kind == .image, FollowingStore.captionPhotos {
                                saved = await FollowingCaptions.caption(saved)
                            }
                        } else {
                            saved = try await connection.save(clipID: clip.id)
                        }
                        FoundLibrary.shared.addFollowed(saved, source: link.absoluteString, label: source.label, context: context)
                        FollowingStore.addPulled(source.id)
                        summary.saved += 1
                    } catch {
                        if FoundMediaFetch.RedGifsFollowSession.waitingForWiFi(error) {
                            // Try this clip again next time.
                            seen.removeLast()
                            seenSet.remove(clip.id)
                            throw error
                        }
                        // A clip that can't be fetched is skipped for good; the rest still come.
                    }
                }
            } catch {
                if FoundMediaFetch.RedGifsFollowSession.waitingForWiFi(error) {
                    summary.waitingForWiFi = true
                    break sourceLoop
                }
                if error is CancellationError { break sourceLoop }
                lastError = error.localizedDescription
            }
            update(source.id) {
                $0.lastCheckedAt = Date()
                $0.lastError = lastError
            }
        }
        FollowingStore.seen = seen
        if !summary.waitingForWiFi { FollowingStore.lastRun = Date() }
        status = describe(summary)
        return summary
    }

    func describe(_ summary: Summary) -> String {
        if let skipped = summary.skipped, summary.saved == 0 { return "Not checked: \(skipped)." }
        if summary.waitingForWiFi { return summary.saved > 0 ? "Saved \(summary.saved), then waiting for Wi-Fi." : "Waiting for Wi-Fi." }
        switch summary.saved {
        case 0: return "Nothing new."
        case 1: return "Saved 1 new item to Found."
        default: return "Saved \(summary.saved) new items to Found."
        }
    }

    /// Check now from the Following page or Found's menu.
    func checkNow(context: ModelContext) {
        guard !running else { return }
        Task { await check(context: context, manual: true) }
    }

    // MARK: The list

    private func update(_ id: UUID, _ change: (inout RedGifsFollow.Source) -> Void) {
        var all = FollowingStore.sources
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        change(&all[index])
        FollowingStore.sources = all
    }
}

/// Puts his next unused caption on a followed photo as it comes in (his request: "from my list of
/// captions"). The words are drawn on the picture the same way as Studio's captions (at the bottom, in
/// the style he last used in Found's caption editor), the plain picture is replaced by the captioned
/// one, and the caption is marked used. No list, or every caption used: the photo comes in as it is.
/// Nothing is screened (his rule for what he brings in); no model is loaded.
@MainActor
enum FollowingCaptions {
    static func caption(_ saved: FoundMediaFetch.Saved) async -> FoundMediaFetch.Saved {
        let store = CaptionListStore.shared
        store.loadIfNeeded()
        guard let entry = store.ready.first else { return saved }
        let words = entry.text
        let original = Storage.imagesDirectory.appending(path: saved.fileName)
        let style = UserDefaults.standard.string(forKey: "foundCaptionStyle").flatMap(CaptionOverlay.Style.init(rawValue:)) ?? .outline
        let made = await Task.detached(priority: .utility) { () -> Data? in
            guard let data = try? Data(contentsOf: original), let image = UIImage(data: data) else { return nil }
            return CaptionRenderer.bake(image, text: words, position: .bottom, style: style).jpegData(compressionQuality: 0.9)
        }.value
        guard let made else { return saved }
        let name = "found-\(UUID().uuidString).jpg"
        do {
            try Storage.writePicture(made, to: Storage.imagesDirectory.appending(path: name))
        } catch {
            return saved
        }
        try? FileManager.default.removeItem(at: original)
        store.markUsed(words)
        return FoundMediaFetch.Saved(fileName: name, kind: .image)
    }
}
