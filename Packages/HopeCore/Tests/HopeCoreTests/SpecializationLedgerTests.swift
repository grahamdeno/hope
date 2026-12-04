import XCTest
@testable import HopeCore

final class SpecializationLedgerTests: XCTestCase {
    func testCopiesThatAppearDuringADrawBelongToThatFolder() {
        var ledger = SpecializationLedger()
        ledger.record(folder: "square", before: ["old": 10], after: ["old": 10, "unet": 100, "decoder": 20])
        XCTAssertEqual(ledger.entries["square"], ["unet": 100, "decoder": 20])
    }

    func testTwoShapesOfTheSameSizeAreBothProtected() {
        var ledger = SpecializationLedger()
        ledger.record(folder: "square", before: [:], after: ["s": 100])
        ledger.record(folder: "portrait", before: ["s": 100], after: ["s": 100, "p": 100])
        XCTAssertEqual(ledger.protectedRoots { _ in true }, ["s", "p"])
    }

    func testANewPrepareReplacesTheFoldersOlderCopyOfTheSameSize() {
        var ledger = SpecializationLedger(entries: ["square": ["s1": 100, "enc": 20]])
        // After an app or iOS update the square folder prepares again.
        ledger.record(folder: "square", before: ["s1": 100, "enc": 20], after: ["s1": 100, "enc": 20, "s2": 100])
        XCTAssertEqual(ledger.entries["square"], ["s2": 100, "enc": 20])
    }

    func testAFolderPreparedBeforeTheRecordAdoptsUnclaimedCopies() {
        var ledger = SpecializationLedger(entries: ["portrait": ["p": 100]])
        ledger.record(folder: "square", before: ["p": 100, "s": 100], after: ["p": 100, "s": 100])
        XCTAssertEqual(ledger.entries["square"], ["s": 100])
        // Drawing again changes nothing.
        ledger.record(folder: "square", before: ["p": 100, "s": 100, "x": 5], after: ["p": 100, "s": 100, "x": 5])
        XCTAssertEqual(ledger.entries["square"], ["s": 100])
    }

    func testARemovedFolderNoLongerProtectsItsCopies() {
        var ledger = SpecializationLedger(entries: ["square": ["s": 100], "gone": ["g": 100]])
        let installed: (String) -> Bool = { $0 == "square" }
        XCTAssertEqual(ledger.protectedRoots(folderExists: installed), ["s"])
        ledger.forget(folderExists: installed, rootExists: { $0 != "missing" })
        XCTAssertEqual(ledger.entries, ["square": ["s": 100]])
    }

    func testRelativePaths() {
        let base = URL(fileURLWithPath: "/a/b", isDirectory: true)
        XCTAssertEqual(SpecializationLedger.relative(URL(fileURLWithPath: "/a/b/c/d"), to: base), "c/d")
        XCTAssertNil(SpecializationLedger.relative(URL(fileURLWithPath: "/a/bc/d"), to: base))
        XCTAssertNil(SpecializationLedger.relative(URL(fileURLWithPath: "/a/b"), to: base))
    }
}
