import XCTest
@testable import HopeCore

final class StoryLayoutTests: XCTestCase {
    func testBlankLinesMakeParagraphsAndSingleLinesJoin() {
        let body = "FACT_A one\nFACT_A two\n\nFACT_B\n\n\nFACT_C"
        XCTAssertEqual(StoryLayout.blocks(body), [.paragraph("FACT_A one FACT_A two"), .paragraph("FACT_B"), .paragraph("FACT_C")])
    }

    func testWithoutBlankLinesEachLineIsAParagraph() {
        XCTAssertEqual(StoryLayout.blocks("FACT_A\nFACT_B"), [.paragraph("FACT_A"), .paragraph("FACT_B")])
    }

    func testRepeatedTitleHeadingsAndMarkdownComeOff() {
        let body = "# **NAME_A**\n\nPart 2\n\n**FACT_A** and *FACT_B*\n\n* * *\n\n***\n\nFACT_C\n\n---"
        XCTAssertEqual(StoryLayout.blocks(body, title: "NAME_A"),
                       [.paragraph("FACT_A and *FACT_B*"), .sceneBreak, .paragraph("FACT_C")])
    }

    func testWindowsLineEndings() {
        XCTAssertEqual(StoryLayout.blocks("FACT_A\r\n\r\nFACT_B"), [.paragraph("FACT_A"), .paragraph("FACT_B")])
    }
}
