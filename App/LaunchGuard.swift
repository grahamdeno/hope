import Foundation
import UIKit
import BackgroundTasks
import HopeCore

/// iOS can start Hope with the phone locked: its night jobs (prepared audio, comics, Following) wake it
/// on the charger with the screen off. Before 2026-12-09 the store had complete protection, so such a
/// start couldn't open it and Hope stopped itself (`Storage.makeContainer`): a crash every night. A
/// start before the first unlock after a restart can't read the store or the settings file at all, and
/// what it read as blank settings looked like a first launch (her chat model choice went back to the
/// default, so the first-run download came back).
///
/// Now the store and the settings file are readable after the first unlock (like iOS's own default),
/// so night jobs run with the phone locked. When they still can't be read (before the first unlock),
/// this launch touches nothing: no store, no settings, no model checks. Hope's night jobs end at once,
/// and the process quits quietly as soon as the phone is unlocked, so the next open is a normal start.
@MainActor
enum LaunchGuard {
    /// Decided once, at launch.
    static let isLockedLaunch: Bool = computeLocked()

    private static let probeKey = "launchProbe"

    /// Paths without side effects (`Storage.directory` creates folders and sets protection).
    private static var hopeFolder: URL {
        URL.applicationSupportDirectory.appending(path: "Hope", directoryHint: .isDirectory)
    }
    private static var storeURL: URL { hopeFolder.appending(path: "Hope.store") }
    /// Written on every normal start, readable after the first unlock. Its presence says the settings
    /// file should hold `probeKey`; a blank answer then means the settings file can't be read yet.
    private static var probeFile: URL { hopeFolder.appending(path: ".launch-probe") }

    private static func computeLocked() -> Bool {
        let fm = FileManager.default
        // A fresh install has nothing to protect.
        guard fm.fileExists(atPath: storeURL.path) else { return false }
        guard let handle = try? FileHandle(forReadingFrom: storeURL) else { return true }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 16), head.count == 16 else { return true }
        if fm.fileExists(atPath: probeFile.path) {
            guard (try? Data(contentsOf: probeFile)) != nil else { return true }
            if !UserDefaults.standard.bool(forKey: probeKey) { return true }
        }
        return false
    }

    /// A normal start: records that the settings file was readable, and gives the store, its folder and
    /// the settings file the after-first-unlock class so the next locked start can read them.
    static func markNormalLaunch() {
        UserDefaults.standard.set(true, forKey: probeKey)
        let fm = FileManager.default
        try? fm.createDirectory(at: hopeFolder, withIntermediateDirectories: true)
        Storage.protectStore(hopeFolder)
        if !fm.fileExists(atPath: probeFile.path) {
            try? Data("1".utf8).write(to: probeFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        Storage.protectStore(probeFile)
        Storage.protectStoreFiles()
        if let bundle = Bundle.main.bundleIdentifier {
            let prefs = URL.libraryDirectory.appending(path: "Preferences/\(bundle).plist")
            try? fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                  ofItemAtPath: prefs.path)
        }
    }

    /// A locked start: every night job ends at once (nothing is read or written), and Hope quits as
    /// soon as the phone is unlocked while it's in the background.
    static func waitForUnlock() {
        let ids = [AudioPrep.taskIdentifier, NightlyComic.identifier, NightMode.queuedJobsIdentifier,
                   FollowingSync.refreshID, FollowingSync.processingID, DayReviewScheduler.identifier,
                   MorningMessage.identifier]
        for id in ids {
            BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { task in
                task.setTaskCompleted(success: false)
            }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main
        ) { _ in
            // The store and settings are readable now; a fresh start loads them properly.
            exit(0)
        }
    }
}
