import XCTest
@testable import HopeCore

final class CacheHygieneTests: XCTestCase {
    private var root: URL!
    private var caches: URL!
    private var temporary: URL!
    private var models: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var old: Date { now.addingTimeInterval(-3_600) }
    private var fresh: Date { now.addingTimeInterval(-30) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "hygiene-\(UUID().uuidString)", directoryHint: .isDirectory)
        caches = root.appending(path: "Library/Caches", directoryHint: .isDirectory)
        temporary = root.appending(path: "tmp", directoryHint: .isDirectory)
        models = root.appending(path: "Library/Application Support/Hope/Models", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testKeepsTheNewestFinishedCopyAndRemovesOlderOnesOfTheSameSize() throws {
        let keep = try weights("com.apple.e5rt.e5bundlecache/21F79/new/kept.bundle/weights/weights1.bin", bytes: 100, modified: old)
        let drop = try weights("com.apple.e5rt.e5bundlecache/21F79/old/gone.bundle/weights/weights1.bin", bytes: 100, modified: old.addingTimeInterval(-10))
        let staging = try weights("com.apple.e5rt.e5bundlecache/21F79/stale.tmp.9_9.bundle/weights/weights1.bin", bytes: 100, modified: old.addingTimeInterval(-20))
        let otherModel = try weights("com.apple.e5rt.e5bundlecache/21F79/other/other.bundle/weights/weights1.bin", bytes: 40, modified: old)
        let writing = try weights("com.apple.e5rt.e5bundlecache/21F79/live.tmp.1_2.bundle/weights/weights1.bin", bytes: 100, modified: fresh)
        let installed = try weights(models.appending(path: "UnetChunk1.mlmodelc/weights/weight.bin"), bytes: 100, modified: old)

        let report = CacheHygiene.prune(caches: caches, temporary: temporary, now: now, minimumAge: 600)

        XCTAssertTrue(FileManager.default.fileExists(atPath: keep.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: drop.deletingLastPathComponent().deletingLastPathComponent().path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.deletingLastPathComponent().deletingLastPathComponent().path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: otherModel.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: writing.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: installed.path))
        XCTAssertEqual(report.removed.map(\.path).filter { $0.contains("gone.bundle") }.count, 1)
        XCTAssertGreaterThan(report.removedBytes, 0)
    }

    func testTwoFoldersUnderOneCacheAreJudgedSeparately() throws {
        let keep = try weights("com.apple.e5rt.e5bundlecache/21F79/newer/weights/weights1.bin", bytes: 100, modified: old)
        let drop = try weights("com.apple.e5rt.e5bundlecache/21F79/older/weights/weights1.bin", bytes: 100, modified: old.addingTimeInterval(-50))
        let parent = caches.appending(path: "com.apple.e5rt.e5bundlecache")

        _ = CacheHygiene.prune(caches: caches, temporary: temporary, now: now, minimumAge: 600)

        XCTAssertTrue(FileManager.default.fileExists(atPath: keep.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: drop.deletingLastPathComponent().deletingLastPathComponent().path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: parent.path))
    }

    func testASingleFinishedCopyStaysAndAnOldStagingCopyGoes() throws {
        let only = try weights("hash/only.bundle/weights/weights1.bin", bytes: 80, modified: old)
        let orphan = try weights("orphan.tmp.4_4.bundle/weights/weights1.bin", bytes: 80, modified: old)
        let lone = try weights("lone.tmp.7_7.bundle/weights/weights1.bin", bytes: 15, modified: old)

        _ = CacheHygiene.prune(caches: caches, temporary: temporary, now: now, minimumAge: 600)

        XCTAssertTrue(FileManager.default.fileExists(atPath: only.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: lone.path))
    }

    func testStaleDownloadTempGoesAndALiveOneStays() throws {
        let stale = try temp("CFNetworkDownload_rrFowJ.tmp", bytes: 50, modified: old)
        let live = try temp("CFNetworkDownload_live.tmp", bytes: 50, modified: fresh)
        let partial = try temp("model.part.partial", bytes: 50, modified: old)
        let note = try temp("hope-uitest.txt", bytes: 4, modified: old)

        _ = CacheHygiene.prune(caches: caches, temporary: temporary, now: now, minimumAge: 600)

        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: live.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: note.path))
    }

    func testASymlinkToTheInstalledModelIsNotFollowed() throws {
        let installed = try weights(models.appending(path: "real/weights/weights1.bin"), bytes: 60, modified: old)
        let link = caches.appending(path: "link.bundle/weights/weights1.bin")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: installed)

        _ = CacheHygiene.prune(caches: caches, temporary: temporary, now: now, minimumAge: 600)

        XCTAssertTrue(FileManager.default.fileExists(atPath: installed.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: link.path))
    }

    func testAProtectedCopyStaysEvenWhenANewerOneHasTheSameSize() throws {
        // The square and portrait packs of one model: same size, both in use.
        let square = try weights("com.apple.e5rt.e5bundlecache/21F79/a/square.bundle/weights/weights1.bin", bytes: 100, modified: old.addingTimeInterval(-60))
        let portrait = try weights("com.apple.e5rt.e5bundlecache/21F79/b/portrait.bundle/weights/weights1.bin", bytes: 100, modified: old)
        let leftover = try weights("com.apple.e5rt.e5bundlecache/21F79/c/leftover.bundle/weights/weights1.bin", bytes: 100, modified: old.addingTimeInterval(-120))

        let report = CacheHygiene.prune(caches: caches, temporary: temporary, now: now, minimumAge: 600,
                                        protected: ["com.apple.e5rt.e5bundlecache/21F79/a/square.bundle"])

        XCTAssertTrue(FileManager.default.fileExists(atPath: square.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: portrait.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: leftover.path))
        XCTAssertEqual(report.removed.count, 1)
    }

    func testSnapshotListsFinishedCopiesRelativeToTheCache() throws {
        _ = try weights("com.apple.e5rt.e5bundlecache/21F79/a/one.bundle/weights/weights1.bin", bytes: 100, modified: old)
        _ = try weights("com.apple.e5rt.e5bundlecache/21F79/live.tmp.1_2.bundle/weights/weights1.bin", bytes: 50, modified: fresh)

        let snapshot = CacheHygiene.snapshot(caches: caches)

        XCTAssertEqual(snapshot, ["com.apple.e5rt.e5bundlecache/21F79/a/one.bundle": 100])
    }

    private func weights(_ relative: String, bytes: Int, modified: Date) throws -> URL {
        try weights(caches.appending(path: relative), bytes: bytes, modified: modified)
    }

    private func weights(_ url: URL, bytes: Int, modified: Date) throws -> URL {
        try write(url, bytes: bytes, modified: modified)
    }

    private func temp(_ name: String, bytes: Int, modified: Date) throws -> URL {
        try write(temporary.appending(path: name), bytes: bytes, modified: modified)
    }

    private func write(_ url: URL, bytes: Int, modified: Date) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: Data(repeating: 7, count: bytes))
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        return url
    }
}
