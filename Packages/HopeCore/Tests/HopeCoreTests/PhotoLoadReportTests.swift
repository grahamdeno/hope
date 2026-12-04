import XCTest
@testable import HopeCore

final class PhotoLoadReportTests: XCTestCase {
    func testAFreshPrepareIsNamed() {
        let line = PhotoLoadReport.line(readySeconds: 370, totalSeconds: 455, freshCopies: 4, reusedLoaded: false, outcome: .done)
        XCTAssertEqual(line, "picture done in 7 min 35 s; photo model ready in 6 min 10 s; prepared fresh for this phone (4 new copies)")
    }

    func testAReusedCopy() {
        let line = PhotoLoadReport.line(readySeconds: 42, totalSeconds: 95, freshCopies: 0, reusedLoaded: false, outcome: .done)
        XCTAssertEqual(line, "picture done in 1 min 35 s; photo model ready in 42 s; reused its prepared copy")
    }

    func testStoppedBeforeTheFirstStep() {
        let line = PhotoLoadReport.line(readySeconds: nil, totalSeconds: 60, freshCopies: 1, reusedLoaded: false, outcome: .stopped)
        XCTAssertEqual(line, "picture stopped after 1 min; prepared fresh for this phone (1 new copy)")
    }

    func testAlreadyInMemory() {
        XCTAssertTrue(PhotoLoadReport.line(readySeconds: 1, totalSeconds: 50, freshCopies: 0, reusedLoaded: true, outcome: .failed)
            .hasSuffix("model was already in memory"))
    }
}
