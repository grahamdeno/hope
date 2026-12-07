import XCTest
@testable import HopeCore

final class LinkQueueTests: XCTestCase {
    func testRecordsRoundTrip() {
        let records = [LinkQueue.Record(kind: .library, link: "https://example.com/s/a", page: "A.html", tries: 2),
                       LinkQueue.Record(kind: .file, file: "B.mp4")]
        XCTAssertEqual(LinkQueue.decode(LinkQueue.encode(records)), records)
        XCTAssertEqual(LinkQueue.decode(nil), [])
    }

    func testFileNamesStayInsideTheFolder() {
        let bad = [LinkQueue.Record(kind: .file, file: "../x"), LinkQueue.Record(kind: .library, link: "https://e.com", page: ".hidden")]
        XCTAssertEqual(LinkQueue.decode(LinkQueue.encode(bad)), [])
    }

    func testStatusClasses() {
        XCTAssertEqual(LinkQueue.classify(status: 200), .ok)
        XCTAssertEqual(LinkQueue.classify(status: 429), .transient)
        XCTAssertEqual(LinkQueue.classify(status: 503), .transient)
        XCTAssertEqual(LinkQueue.classify(status: 404), .gone)
        XCTAssertEqual(LinkQueue.classify(status: 403), .gone)
    }

    func testTransientErrors() {
        XCTAssertTrue(LinkQueue.isTransient(URLError(.networkConnectionLost)))
        XCTAssertTrue(LinkQueue.isTransient(URLError(.cancelled)))
        XCTAssertTrue(LinkQueue.isTransient(CancellationError()))
        XCTAssertFalse(LinkQueue.isTransient(URLError(.badURL)))
        XCTAssertFalse(LinkQueue.isTransient(NSError(domain: "other", code: 1)))
    }

    func testRetryDelaysGrowAndCap() {
        XCTAssertEqual(LinkQueue.retryDelay(attempt: 1), 2)
        XCTAssertEqual(LinkQueue.retryDelay(attempt: 2), 5)
        XCTAssertEqual(LinkQueue.retryDelay(attempt: 9), 10)
    }
}
