import XCTest
@testable import HopeCore

/// Where Hope's files are counted. Sizes come from the same measurement as the report, so a
/// filesystem that rounds up to a block still has to add up and must not follow a shape-view link.
final class StorageSurveyTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "storage-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testNamesModelsLabelsLeftoversAndAddsUp() throws {
        let container = root.appending(path: "container", directoryHint: .isDirectory)
        let support = container.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        let hope = support.appending(path: "Hope", directoryHint: .isDirectory)
        let group = root.appending(path: "group", directoryHint: .isDirectory)

        let lexiName = ModelCatalog.standard.fileName
        let lexi = try write(hope.appending(path: "Models/huggingface/models/bartowski/Llama-3.1-8B-Lexi-Uncensored-V2-GGUF/\(lexiName)"), count: 500)
        let marker = try write(hope.appending(path: "Models/installed.json"), count: 20)
        let stheno = HostedCatalog.stheno
        let sthenoFile = try write(hope.appending(path: "Models/hosted/\(stheno.fileName)"), count: 800)
        let sthenoPart = try write(hope.appending(path: "Models/hosted/\(stheno.parts[0].asset).part"), count: 300)
        let lunaris = HostedCatalog.lunaris
        let lunarisFile = try write(hope.appending(path: "Models/hosted/\(lunaris.fileName)"), count: 400)
        let lunarisJoin = try write(hope.appending(path: "Models/hosted/\(lunaris.fileName).joining"), count: 400)
        let wren = HostedCatalog.wren
        let wrenFile = try write(hope.appending(path: "Models/hosted/\(wren.fileName)"), count: 450)

        let wai = try write(hope.appending(path: "Models/Image/wai17/Unet.mlmodelc/weights/weight.bin"), count: 700)
        let staging = try write(hope.appending(path: "Models/Image/staging-character/part.bin"), count: 600)
        let building = try write(hope.appending(path: "Models/Image/building-private/part.bin"), count: 550)
        let portrait = try write(hope.appending(path: "Models/Image/shapes/wai17-portrait/Unet.mlmodelc/weights/weight.bin"), count: 8_000)
        let viewLink = hope.appending(path: "Models/Image/shapes/view-wai17-portrait/Unet.mlmodelc/weights/weight.bin")
        try FileManager.default.createDirectory(at: viewLink.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: viewLink, withDestinationURL: portrait)
        let shapeStaging = try write(hope.appending(path: "Models/Image/shapes/staging-character-landscape/part.bin"), count: 250)
        let shapeBuilding = try write(hope.appending(path: "Models/Image/shapes/building-wai17-portrait/part.bin"), count: 260)
        let video = try write(hope.appending(path: "Models/Video/ready.bin"), count: 320)
        let videoStaging = try write(hope.appending(path: "Models/staging-video/part.bin"), count: 330)
        let videoBuilding = try write(hope.appending(path: "Models/building-video/part.bin"), count: 340)
        let visionName = VisionCatalog.current.model.fileName
        let vision = try write(hope.appending(path: "Models/Vision/huggingface/models/repo/\(visionName)"), count: 360)
        let imported = try write(hope.appending(path: "Models/imported/custom.gguf"), count: 150)
        let photo = try write(hope.appending(path: "Images/pic.bin"), count: 90)
        let store = try write(hope.appending(path: "Hope.store"), count: 40)
        let replaced = try write(support.appending(path: "Hope-replaced/old.bin"), count: 1_000)
        let restore = try write(support.appending(path: "Hope-restore/new.bin"), count: 80)
        let document = try write(container.appending(path: "Documents/note.txt"), count: 15)
        let downloads = try write(container.appending(path: "Library/Caches/com.apple.nsurlsessiond/Downloads/task.tmp"), count: 2_000)
        let coreML = try write(container.appending(path: "Library/Caches/com.apple.e5rt.e5bundlecache/bundle.bin"), count: 3_000)
        let smallCache = try write(container.appending(path: "Library/Caches/small/a.bin"), count: 12)
        let compiled = try write(container.appending(path: "tmp/ABC.mlmodelc/weights/weight.bin"), count: 4_000)
        let otherTemp = try write(container.appending(path: "tmp/reddit.mp4"), count: 18)
        let prefs = try write(container.appending(path: "Library/Preferences/prefs.plist"), count: 9)
        let shared = try write(group.appending(path: "ShareInbox/clip.bin"), count: 70)

        let report = StorageSurvey.measure(StorageRoots(
            container: container,
            applicationSupport: support,
            documents: container.appending(path: "Documents", directoryHint: .isDirectory),
            caches: container.appending(path: "Library/Caches", directoryHint: .isDirectory),
            temporary: container.appending(path: "tmp", directoryHint: .isDirectory),
            appGroup: group
        ))

        XCTAssertEqual(report.lines.map(\.title), ["Hope", "Replaced data", "Restore waiting", "Documents", "Caches", "Temporary files", "App Group", "Other"])
        XCTAssertEqual(report.total, StorageSurvey.bytes(at: container) + StorageSurvey.bytes(at: group))
        for row in report.lines { assertChildrenSum(row) }

        let lexiLine = try line(report, title: ModelCatalog.standard.displayName)
        XCTAssertEqual(lexiLine.bytes, StorageSurvey.bytes(at: lexi))
        XCTAssertEqual(lexiLine.note, "huggingface/models/bartowski/Llama-3.1-8B-Lexi-Uncensored-V2-GGUF/\(lexiName)")

        let sthenoLine = try line(report, title: stheno.displayName)
        XCTAssertEqual(sthenoLine.note, StorageSurvey.downloadLeftoverNote)
        XCTAssertEqual(sthenoLine.bytes, StorageSurvey.bytes(at: sthenoFile) + StorageSurvey.bytes(at: sthenoPart))
        let lunarisLine = try line(report, title: lunaris.displayName)
        XCTAssertEqual(lunarisLine.note, StorageSurvey.downloadLeftoverNote)
        XCTAssertEqual(lunarisLine.bytes, StorageSurvey.bytes(at: lunarisFile) + StorageSurvey.bytes(at: lunarisJoin))
        let wrenLine = try line(report, title: wren.displayName)
        XCTAssertNil(wrenLine.note)
        XCTAssertEqual(wrenLine.bytes, StorageSurvey.bytes(at: wrenFile))

        let waiTitle = ImageModelCatalog.spec(.wai17).displayName
        let characterTitle = ImageModelCatalog.spec(.character).displayName
        let privateTitle = ImageModelCatalog.spec(.privateModel).displayName
        let waiLine = try line(report, title: waiTitle, note: nil)
        XCTAssertEqual(waiLine.bytes, StorageSurvey.bytes(at: wai))
        let stagingLine = try line(report, title: characterTitle, note: StorageSurvey.interruptedNote)
        XCTAssertEqual(stagingLine.bytes, StorageSurvey.bytes(at: staging))
        let buildingLine = try line(report, title: privateTitle, note: StorageSurvey.notMovedNote)
        XCTAssertEqual(buildingLine.bytes, StorageSurvey.bytes(at: building))

        let portraitTitle = "Portrait · \(waiTitle)"
        let portraitLine = try line(report, title: portraitTitle, note: nil)
        XCTAssertEqual(portraitLine.bytes, StorageSurvey.bytes(at: portrait))
        let viewLine = try line(report, title: portraitTitle, note: StorageSurvey.linksOnlyNote)
        XCTAssertEqual(viewLine.bytes, StorageSurvey.bytes(at: viewLink))
        XCTAssertLessThan(viewLine.bytes, portraitLine.bytes)
        let landscapeTitle = "Landscape · \(characterTitle)"
        let shapeStagingLine = try line(report, title: landscapeTitle, note: StorageSurvey.interruptedNote)
        XCTAssertEqual(shapeStagingLine.bytes, StorageSurvey.bytes(at: shapeStaging))
        let shapeBuildingLine = try line(report, title: portraitTitle, note: StorageSurvey.notMovedNote)
        XCTAssertEqual(shapeBuildingLine.bytes, StorageSurvey.bytes(at: shapeBuilding))

        XCTAssertEqual(try line(report, title: "Video").bytes, StorageSurvey.bytes(at: video))
        let videoStagingLine = try line(report, title: "Video model", note: StorageSurvey.interruptedNote)
        XCTAssertEqual(videoStagingLine.bytes, StorageSurvey.bytes(at: videoStaging))
        let videoBuildingLine = try line(report, title: "Video model", note: StorageSurvey.notMovedNote)
        XCTAssertEqual(videoBuildingLine.bytes, StorageSurvey.bytes(at: videoBuilding))
        XCTAssertEqual(try line(report, title: VisionCatalog.current.model.displayName).bytes, StorageSurvey.bytes(at: vision))
        XCTAssertEqual(try line(report, title: "custom.gguf").bytes, StorageSurvey.bytes(at: imported))
        XCTAssertEqual(try line(report, title: "Images").bytes, StorageSurvey.bytes(at: photo))
        XCTAssertEqual(try line(report, title: "Other in Hope").bytes, StorageSurvey.bytes(at: store))
        XCTAssertEqual(try line(report, title: "Other in Models").bytes, StorageSurvey.bytes(at: marker))
        XCTAssertFalse(flat(report).contains { $0.title == "pic.bin" || $0.title == "clip.bin" })

        XCTAssertEqual(try line(report, title: "Replaced data").note, StorageSurvey.replacedNote)
        XCTAssertEqual(try line(report, title: "Replaced data").bytes, StorageSurvey.bytes(at: replaced))
        XCTAssertEqual(try line(report, title: "Restore waiting").note, StorageSurvey.restoreNote)
        XCTAssertEqual(try line(report, title: "Restore waiting").bytes, StorageSurvey.bytes(at: restore))
        XCTAssertEqual(try line(report, title: "Documents").bytes, StorageSurvey.bytes(at: document))
        XCTAssertEqual(try line(report, title: "Background downloads").note, StorageSurvey.backgroundDownloadsNote)
        XCTAssertEqual(try line(report, title: "Background downloads").bytes, StorageSurvey.bytes(at: downloads))
        XCTAssertEqual(try line(report, title: "Core ML specialized models").note, StorageSurvey.coreMLNote)
        XCTAssertEqual(try line(report, title: "Core ML specialized models").bytes, StorageSurvey.bytes(at: coreML))
        XCTAssertEqual(try line(report, title: "Other caches").bytes, StorageSurvey.bytes(at: smallCache))
        XCTAssertEqual(try line(report, title: "Core ML compile temporary").note, StorageSurvey.compileTempNote)
        XCTAssertEqual(try line(report, title: "Core ML compile temporary").bytes, StorageSurvey.bytes(at: compiled))
        XCTAssertEqual(try line(report, title: "Other temporary files").bytes, StorageSurvey.bytes(at: otherTemp))
        XCTAssertEqual(try line(report, title: "App Group").bytes, StorageSurvey.bytes(at: shared))
        XCTAssertEqual(try line(report, title: "Other").note, StorageSurvey.otherNote)
        XCTAssertEqual(try line(report, title: "Other").bytes, StorageSurvey.bytes(at: prefs))
    }

    func testEmptyTreeStillListsEveryPlace() {
        let container = root.appending(path: "empty", directoryHint: .isDirectory)
        let report = StorageSurvey.measure(StorageRoots(
            container: container,
            applicationSupport: container.appending(path: "Library/Application Support"),
            documents: container.appending(path: "Documents"),
            caches: container.appending(path: "Library/Caches"),
            temporary: container.appending(path: "tmp"),
            appGroup: nil
        ))
        XCTAssertEqual(report.total, 0)
        let titles = flat(report).map(\.title)
        for place in ["Hope", "Models", "Hosted", "Image", "Shapes", "Video", "Vision", "Imported", "Images",
                      "Replaced data", "Restore waiting", "Documents", "Caches", "Temporary files", "App Group", "Other"] {
            XCTAssertTrue(titles.contains(place), place)
        }
        XCTAssertEqual(flat(report).first { $0.title == "App Group" }?.note, "No app group container.")
        XCTAssertFalse(titles.contains("Core ML specialized models"))
        XCTAssertFalse(titles.contains("Background downloads"))
    }

    func testCacheAndTemporaryDetailNamesLargeFilesAndFoldsSmallOnes() throws {
        let container = root.appending(path: "detail", directoryHint: .isDirectory)
        let caches = container.appending(path: "Library/Caches", directoryHint: .isDirectory)
        let tmp = container.appending(path: "tmp", directoryHint: .isDirectory)
        let bundle = caches.appending(path: "com.grahamdeno.hope", directoryHint: .isDirectory)

        let big = try writeLarge(bundle.appending(path: "fsCachedData/big.bin"), bytes: 1_200_000)
        let tiny = try write(bundle.appending(path: "fsCachedData/tiny.bin"), count: 100)
        let smallDir = try write(bundle.appending(path: "smalldir/x.bin"), count: 50)
        // Each file stays under the 1 MB cutoff, including a block-size round-up. Together the folder crosses it.
        var wideFiles: [URL] = []
        for index in 0..<20 {
            let file = try write(bundle.appending(path: "wide/w\(index).bin"), count: 60_000)
            XCTAssertLessThan(StorageSurvey.bytes(at: file), StorageSurvey.namedFileMinimum)
            wideFiles.append(file)
        }
        let wideBytes = wideFiles.reduce(Int64(0)) { $0 + StorageSurvey.bytes(at: $1) }
        XCTAssertGreaterThanOrEqual(wideBytes, StorageSurvey.namedFileMinimum)
        var buriedURL = bundle
        for index in 0..<12 {
            buriedURL = buriedURL.appending(path: "d\(index)", directoryHint: .isDirectory)
        }
        let buried = try writeLarge(buriedURL.appending(path: "buried.bin"), bytes: 1_300_000)
        try FileManager.default.createDirectory(at: caches.appending(path: "com.apple.nsurlsessiond"), withIntermediateDirectories: true)

        let clip = try writeLarge(tmp.appending(path: "clip-render.bin"), bytes: 1_400_000)
        let part = try writeLarge(tmp.appending(path: "scratch/part.bin"), bytes: 1_500_000)
        let little = try write(tmp.appending(path: "scratch/little.bin"), count: 20)
        let note = try write(tmp.appending(path: "note.txt"), count: 10)

        let report = StorageSurvey.measure(roots(container))
        for row in report.lines { assertChildrenSum(row) }
        XCTAssertNotNil(try? FileManager.default.attributesOfItem(atPath: big.path))

        let bundleLine = try line(report, title: "com.grahamdeno.hope")
        XCTAssertEqual(bundleLine.bytes, StorageSurvey.bytes(at: bundle))
        let cached = try line(report, title: "fsCachedData")
        XCTAssertEqual(cached.bytes, StorageSurvey.bytes(at: big) + StorageSurvey.bytes(at: tiny))
        XCTAssertEqual(try line(report, title: "big.bin").bytes, StorageSurvey.bytes(at: big))
        XCTAssertEqual(cached.children.first { $0.title == "Other items" }?.bytes, StorageSurvey.bytes(at: tiny))
        XCTAssertFalse(flat(report).contains { $0.title == "tiny.bin" || $0.title == "smalldir" || $0.title == "x.bin" })
        XCTAssertEqual(bundleLine.bytes, cached.bytes + wideBytes + StorageSurvey.bytes(at: buried) + StorageSurvey.bytes(at: smallDir))

        let wide = try line(report, title: "wide")
        XCTAssertEqual(wide.note, StorageSurvey.smallerFilesNote)
        XCTAssertEqual(wide.bytes, wideBytes)
        XCTAssertTrue(wide.children.isEmpty)
        XCTAssertFalse(flat(report).contains { $0.title.hasPrefix("w") && $0.title.hasSuffix(".bin") })

        XCTAssertTrue(flat(report).contains { $0.title.contains("buried.bin") })
        XCTAssertEqual(try line(report, title: "Background downloads").bytes, 0)
        XCTAssertEqual(try line(report, title: "Background downloads").note, StorageSurvey.backgroundDownloadsNote)

        XCTAssertEqual(try line(report, title: "clip-render.bin").bytes, StorageSurvey.bytes(at: clip))
        let scratch = try line(report, title: "scratch")
        XCTAssertEqual(scratch.bytes, StorageSurvey.bytes(at: part) + StorageSurvey.bytes(at: little))
        XCTAssertEqual(try line(report, title: "part.bin").bytes, StorageSurvey.bytes(at: part))
        XCTAssertEqual(scratch.children.first { $0.title == "Other items" }?.bytes, StorageSurvey.bytes(at: little))
        XCTAssertFalse(flat(report).contains { $0.title == "little.bin" || $0.title == "note.txt" })
        XCTAssertEqual(try line(report, title: "Other temporary files").bytes, StorageSurvey.bytes(at: note))
    }

    func testDetailKeepsTheLargestRowsAndFoldsTheRest() throws {
        let container = root.appending(path: "cap", directoryHint: .isDirectory)
        let bucket = container.appending(path: "Library/Caches/bucket", directoryHint: .isDirectory)
        let extra = 5
        var written: [(name: String, bytes: Int64)] = []
        for index in 0..<(StorageSurvey.detailRowLimit + extra) {
            let name = String(format: "part-%02d.bin", index)
            let url = try writeLarge(bucket.appending(path: name), bytes: Int(StorageSurvey.namedFileMinimum) + (index + 1) * 8_192)
            let size = StorageSurvey.bytes(at: url)
            XCTAssertGreaterThanOrEqual(size, StorageSurvey.namedFileMinimum)
            written.append((name, size))
        }
        written.sort { $0.bytes == $1.bytes ? $0.name < $1.name : $0.bytes > $1.bytes }
        let kept = written.prefix(StorageSurvey.detailRowLimit)
        let folded = written.dropFirst(StorageSurvey.detailRowLimit)

        let report = StorageSurvey.measure(roots(container))
        for row in report.lines { assertChildrenSum(row) }
        let titles = Set(flat(report).map(\.title))
        for item in kept { XCTAssertTrue(titles.contains(item.name), item.name) }
        for item in folded { XCTAssertFalse(titles.contains(item.name), item.name) }
        XCTAssertEqual(try line(report, title: "Other items").bytes, folded.reduce(Int64(0)) { $0 + $1.bytes })
        XCTAssertEqual(try line(report, title: "bucket").bytes, written.reduce(Int64(0)) { $0 + $1.bytes })
    }

    func testClearCachesTouchesOnlyCachesAndTemporary() throws {
        let container = root.appending(path: "clear", directoryHint: .isDirectory)
        let support = container.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        let hope = support.appending(path: "Hope", directoryHint: .isDirectory)
        let group = root.appending(path: "clear-group", directoryHint: .isDirectory)
        let model = try write(hope.appending(path: "Models/model.bin"), count: 500)
        let photo = try write(hope.appending(path: "Images/pic.bin"), count: 90)
        let store = try write(hope.appending(path: "Hope.store"), count: 40)
        let decoy = try write(support.appending(path: "HopeDecoy/note.txt"), count: 30)
        let replaced = try write(support.appending(path: "Hope-replaced/old.bin"), count: 80)
        let restore = try write(support.appending(path: "Hope-restore/new.bin"), count: 70)
        let document = try write(container.appending(path: "Documents/note.txt"), count: 15)
        let prefs = try write(container.appending(path: "Library/Preferences/prefs.plist"), count: 9)
        let shared = try write(group.appending(path: "ShareInbox/clip.bin"), count: 60)
        let cacheFile = try writeLarge(container.appending(path: "Library/Caches/com.grahamdeno.hope/fsCachedData/big.bin"), bytes: 1_200_000)
        let cacheLink = container.appending(path: "Library/Caches/link-to-model")
        try FileManager.default.createSymbolicLink(at: cacheLink, withDestinationURL: model)
        let cacheDirLink = container.appending(path: "Library/Caches/link-to-hope")
        try FileManager.default.createSymbolicLink(at: cacheDirLink, withDestinationURL: hope)
        let tempFile = try writeLarge(container.appending(path: "tmp/clip.bin"), bytes: 1_100_000)

        let kept = [model, photo, store, decoy, replaced, restore, document, prefs, shared]
        let roots = roots(container, appGroup: group)
        let before = Dictionary(uniqueKeysWithValues: kept.map { ($0.path, StorageSurvey.bytes(at: $0)) })
        let report = StorageSurvey.measure(roots)
        XCTAssertEqual(kept.map(\.path).filter { FileManager.default.fileExists(atPath: $0) }.count, kept.count)
        let cacheBytes = try line(report, title: "Caches").bytes
        let tempBytes = try line(report, title: "Temporary files").bytes

        let cleared = StorageSurvey.clearCaches(roots)
        XCTAssertEqual(cleared.failures, [])
        XCTAssertEqual(cleared.removedBytes, cacheBytes + tempBytes)
        XCTAssertEqual(StorageSurvey.bytes(at: roots.caches), 0)
        XCTAssertEqual(StorageSurvey.bytes(at: roots.temporary), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: roots.caches.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: roots.temporary.path))
        XCTAssertNil(try? FileManager.default.attributesOfItem(atPath: cacheFile.path))
        XCTAssertNil(try? FileManager.default.attributesOfItem(atPath: tempFile.path))
        XCTAssertNil(try? FileManager.default.attributesOfItem(atPath: cacheLink.path))
        XCTAssertNil(try? FileManager.default.attributesOfItem(atPath: cacheDirLink.path))
        for url in kept {
            XCTAssertEqual(StorageSurvey.bytes(at: url), before[url.path], url.lastPathComponent)
        }

        let again = StorageSurvey.measure(roots)
        XCTAssertEqual(try line(again, title: "Caches").bytes, 0)
        XCTAssertEqual(try line(again, title: "Temporary files").bytes, 0)
        XCTAssertEqual(try line(again, title: "Hope").bytes, StorageSurvey.bytes(at: hope))
        XCTAssertEqual(try line(again, title: "Replaced data").bytes, StorageSurvey.bytes(at: replaced))
        XCTAssertEqual(try line(again, title: "Restore waiting").bytes, StorageSurvey.bytes(at: restore))
        XCTAssertEqual(try line(again, title: "Documents").bytes, StorageSurvey.bytes(at: document))
        XCTAssertEqual(try line(again, title: "App Group").bytes, StorageSurvey.bytes(at: shared))
    }

    func testClearCachesRefusesProtectedRoots() throws {
        let container = root.appending(path: "refuse", directoryHint: .isDirectory)
        let support = container.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        let model = try write(support.appending(path: "Hope/Models/model.bin"), count: 200)
        let document = try write(container.appending(path: "Documents/note.txt"), count: 20)
        let cacheFile = try write(container.appending(path: "Library/Caches/keep.bin"), count: 40)
        let replaced = try write(support.appending(path: "Hope-replaced/old.bin"), count: 50)
        var swapped = roots(container)
        swapped.caches = support
        swapped.temporary = swapped.documents

        let before = [model, document, cacheFile, replaced].map { ($0, StorageSurvey.bytes(at: $0)) }
        let cleared = StorageSurvey.clearCaches(swapped)
        XCTAssertEqual(cleared.removedBytes, 0)
        XCTAssertEqual(cleared.failures.map(\.path).sorted(), ["Library/Caches", "tmp"])
        XCTAssertTrue(cleared.failures.allSatisfy { $0.message == StorageSurvey.cacheClearRefusedNote })
        for (url, size) in before {
            XCTAssertEqual(StorageSurvey.bytes(at: url), size, url.lastPathComponent)
        }
    }

    func testClearCachesRefusesARootThatContainsProtectedData() throws {
        let container = root.appending(path: "parent", directoryHint: .isDirectory)
        let model = try write(container.appending(path: "Library/Application Support/Hope/Models/model.bin"), count: 200)
        let document = try write(container.appending(path: "Documents/note.txt"), count: 20)
        let cacheFile = try write(container.appending(path: "Library/Caches/keep.bin"), count: 40)
        let tempFile = try write(container.appending(path: "tmp/clip.bin"), count: 30)
        var swapped = roots(container)
        swapped.caches = container

        let tempBytes = StorageSurvey.bytes(at: tempFile)
        let cleared = StorageSurvey.clearCaches(swapped)
        XCTAssertEqual(cleared.failures.map(\.path), ["Library/Caches"])
        XCTAssertEqual(cleared.failures.first?.message, StorageSurvey.cacheClearRefusedNote)
        XCTAssertEqual(cleared.removedBytes, tempBytes)
        XCTAssertNil(try? FileManager.default.attributesOfItem(atPath: tempFile.path))
        for url in [model, document, cacheFile] {
            XCTAssertNotNil(try? FileManager.default.attributesOfItem(atPath: url.path), url.lastPathComponent)
        }
    }

    func testClearCachesReportsAFileThatIsInUse() throws {
        let container = root.appending(path: "busy", directoryHint: .isDirectory)
        let busy = try write(container.appending(path: "Library/Caches/com.grahamdeno.hope/busy.bin"), count: 300)
        let gone = try write(container.appending(path: "Library/Caches/com.grahamdeno.hope/gone.bin"), count: 400)
        let tempFile = try write(container.appending(path: "tmp/also-gone.bin"), count: 50)
        let model = try write(container.appending(path: "Library/Application Support/Hope/Models/model.bin"), count: 200)
        let roots = roots(container)
        _ = StorageSurvey.measure(roots)
        XCTAssertNotNil(try? FileManager.default.attributesOfItem(atPath: busy.path))
        let goneBytes = StorageSurvey.bytes(at: gone)
        let tempBytes = StorageSurvey.bytes(at: tempFile)

        let cleared = StorageSurvey.clearCaches(roots, remove: { url in
            if url.lastPathComponent == "busy.bin" { throw FileInUse() }
            try FileManager.default.removeItem(at: url)
        })
        XCTAssertEqual(cleared.failures.map(\.path), ["Library/Caches/com.grahamdeno.hope/busy.bin"])
        XCTAssertTrue(cleared.failures[0].message.contains("in use"))
        XCTAssertEqual(cleared.removedBytes, goneBytes + tempBytes)
        XCTAssertNotNil(try? FileManager.default.attributesOfItem(atPath: busy.path))
        XCTAssertNotNil(try? FileManager.default.attributesOfItem(atPath: model.path))
        XCTAssertNil(try? FileManager.default.attributesOfItem(atPath: gone.path))
        XCTAssertNil(try? FileManager.default.attributesOfItem(atPath: tempFile.path))
        XCTAssertNotNil(try? FileManager.default.attributesOfItem(atPath: busy.deletingLastPathComponent().path))
    }

    func testCacheClearMayDeleteOnlyInsideTheRoot() throws {
        let container = root.appending(path: "rule", directoryHint: .isDirectory)
        let caches = container.appending(path: "Library/Caches", directoryHint: .isDirectory)
        let model = try write(container.appending(path: "Library/Application Support/Hope/Models/model.bin"), count: 20)
        let cacheFile = try write(caches.appending(path: "keep.bin"), count: 20)
        let link = caches.appending(path: "link-to-model")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: model)
        let escaped = URL(fileURLWithPath: caches.path + "/sub/../../Library/Application Support/Hope/Models/model.bin")

        XCTAssertTrue(StorageSurvey.cacheClearMayDelete(cacheFile, root: caches))
        XCTAssertTrue(StorageSurvey.cacheClearMayDelete(link, root: caches))
        XCTAssertFalse(StorageSurvey.cacheClearMayDelete(caches, root: caches))
        XCTAssertFalse(StorageSurvey.cacheClearMayDelete(model, root: caches))
        XCTAssertFalse(StorageSurvey.cacheClearMayDelete(escaped, root: caches))
    }

    private func write(_ url: URL, count: Int) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: count).write(to: url)
        return url
    }

    /// A file whose length is `bytes`, without writing every byte. The survey counts that length.
    private func writeLarge(_ url: URL, bytes: Int) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: url.path, contents: Data()) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(bytes - 1))
        try handle.write(contentsOf: Data([7]))
        return url
    }

    private func roots(_ container: URL, appGroup: URL? = nil) -> StorageRoots {
        StorageRoots(
            container: container,
            applicationSupport: container.appending(path: "Library/Application Support", directoryHint: .isDirectory),
            documents: container.appending(path: "Documents", directoryHint: .isDirectory),
            caches: container.appending(path: "Library/Caches", directoryHint: .isDirectory),
            temporary: container.appending(path: "tmp", directoryHint: .isDirectory),
            appGroup: appGroup
        )
    }

    private func flat(_ report: StorageReport) -> [StorageLine] {
        var out: [StorageLine] = []
        func walk(_ lines: [StorageLine]) {
            for line in lines {
                out.append(line)
                walk(line.children)
            }
        }
        walk(report.lines)
        return out
    }

    private func line(_ report: StorageReport, title: String, note: String? = nil, file: StaticString = #filePath, line lineNumber: UInt = #line) throws -> StorageLine {
        let matches = flat(report).filter { $0.title == title && (note == nil ? true : $0.note == note) }
        // A nil note argument means the caller named the title only when it is unique.
        let found = note == nil && matches.count > 1 ? matches.filter { $0.note == nil } : matches
        return try XCTUnwrap(found.first, "missing \(title)", file: file, line: lineNumber)
    }

    private func assertChildrenSum(_ line: StorageLine, file: StaticString = #filePath, line lineNumber: UInt = #line) {
        if !line.children.isEmpty {
            XCTAssertEqual(line.children.reduce(Int64(0)) { $0 + $1.bytes }, line.bytes, line.title, file: file, line: lineNumber)
            line.children.forEach { assertChildrenSum($0, file: file, line: lineNumber) }
        }
    }
}

/// Stands in for iOS refusing to delete a file that is in use.
private struct FileInUse: LocalizedError {
    var errorDescription: String? { "The file “busy.bin” couldn’t be removed because it is in use." }

    func testPrivateVarAndVarAreTheSameFolder() {
        XCTAssertEqual(StorageSurvey.canonical("/private/var/folders/x/T/a"), "/var/folders/x/T/a")
        XCTAssertEqual(StorageSurvey.canonical("/private/tmp"), "/tmp")
        XCTAssertEqual(StorageSurvey.canonical("/var/mobile/Containers"), "/var/mobile/Containers")
        XCTAssertEqual(StorageSurvey.canonical("/private/varnish/a"), "/private/varnish/a")
        XCTAssertEqual(StorageSurvey.canonical("/private"), "/private")
        let root = URL(fileURLWithPath: "/var/folders/x/T/caches", isDirectory: true)
        let child = URL(fileURLWithPath: "/private/var/folders/x/T/caches/item.bin")
        XCTAssertTrue(StorageSurvey.cacheClearMayDelete(child, root: root))
    }
}
