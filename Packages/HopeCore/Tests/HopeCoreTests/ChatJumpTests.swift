import XCTest
@testable import HopeCore

final class ChatJumpTests: XCTestCase {
    func testTapAreaMeetsMinimum() {
        XCTAssertGreaterThanOrEqual(ChatJump.visualSize, 44)
        XCTAssertGreaterThanOrEqual(ChatJump.hitSize, 44)
        XCTAssertGreaterThan(ChatJump.hitSize, ChatJump.visualSize)
    }

    func testDistance() {
        XCTAssertEqual(ChatJump.distanceFromBottom(visibleMaxY: 800, contentHeight: 2000), 1200)
        XCTAssertEqual(ChatJump.distanceFromBottom(visibleMaxY: 2034, contentHeight: 2000), -34)
    }

    func testNearBottomHasAGap() {
        // At the end: near.
        XCTAssertTrue(ChatJump.isNearBottom(distance: 0, wasNear: false))
        XCTAssertTrue(ChatJump.isNearBottom(distance: -20, wasNear: true))
        // Between the lines it keeps its last state.
        XCTAssertTrue(ChatJump.isNearBottom(distance: 180, wasNear: true))
        XCTAssertFalse(ChatJump.isNearBottom(distance: 180, wasNear: false))
        // Far up: the button shows.
        XCTAssertFalse(ChatJump.isNearBottom(distance: 241, wasNear: true))
        // Coming back down: hides once within the hide line.
        XCTAssertTrue(ChatJump.isNearBottom(distance: 120, wasNear: false))
    }

    func testSecondPassOnlyWhenShort() {
        XCTAssertTrue(ChatJump.needsSecondPass(distance: 300))
        XCTAssertFalse(ChatJump.needsSecondPass(distance: 0))
        XCTAssertFalse(ChatJump.needsSecondPass(distance: -10))
    }
}
