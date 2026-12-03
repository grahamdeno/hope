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

    private func write(_ url: URL, count: Int) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: count).write(to: url)
        return url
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
