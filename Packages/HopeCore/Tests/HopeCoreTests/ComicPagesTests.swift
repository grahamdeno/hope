import XCTest
@testable import HopeCore

/// Every page of a comic gets its text (build 16, his report that pages were skipped).
final class ComicPagesTests: XCTestCase {
    func testScriptOverSeveralLinesAndNumbers() {
        let text = """
        PANEL 2
        SCENE: SCENE_B
        DIALOGUE: LINE_B
        Panel 1: SCENE: SCENE_A | CAPTION: CAPTION_A
        """
        let panels = Comics.parseNumberedScript(text)
        XCTAssertEqual(panels.map(\.number), [2, 1])
        XCTAssertEqual(panels[0].panel.scene, "SCENE_B")
        XCTAssertEqual(panels[0].panel.dialogue, "LINE_B")
        XCTAssertEqual(panels[1].panel.scene, "SCENE_A")
        XCTAssertEqual(panels[1].panel.caption, "CAPTION_A")
    }

    /// Build 15 regression: a multi-page comic gets text on every page, even when a reply is cut off,
    /// written over several lines, out of order, or fails once.
    func testMultiPageComicHasTextOnAllPages() async {
        struct Flaky: Error {}
        func line(_ n: Int, _ page: Int) -> String {
            "PANEL \(n) | FRAMING: waist-up | SCENE: SCENE_\(page)_\(n) | SPEAKER: NAME_A | DIALOGUE: LINE_\(page)_\(n) | CAPTION: none"
        }
        let panelCounts = [4, 6, 3, 5, 2]
        var pages: [Comics.Page] = []
        for (page, count) in panelCounts.enumerated() {
            var calls = 0
            let result = await Comics.writePage(panelCount: count) { missing in
                calls += 1
                switch (page, calls) {
                case (0, 1): // cut off after two panels
                    return (1...2).map { line($0, page) }.joined(separator: "\n") + "\nPANEL 3 | FRAMING: close-up | SCE"
                case (1, 1): throw Flaky()
                case (2, 1): // one field per line
                    return (1...count).map { "PANEL \($0)\nSCENE: SCENE_\(page)_\($0)\nCAPTION: CAPTION_\($0)" }.joined(separator: "\n")
                case (3, 1): // out of order, one missing
                    return [5, 3, 1, 2].map { line($0, page) }.joined(separator: "\n")
                default:
                    return (missing ?? Array(0..<count)).map { line($0 + 1, page) }.joined(separator: "\n")
                }
            }
            XCTAssertEqual(result.missing, [], "page \(page + 1)")
            var made = Comics.Page(layout: Comics.layout(panels: count))
            made.panels = result.panels
            pages.append(made)
        }
        XCTAssertEqual(Comics.unwrittenPages(pages), [])
        for (page, made) in pages.enumerated() {
            XCTAssertEqual(made.panels.count, panelCounts[page])
            for (i, panel) in made.panels.enumerated() {
                XCTAssertTrue(panel.scene.hasSuffix("_\(i + 1)"), "page \(page + 1) panel \(i + 1): \(panel.scene)")
                XCTAssertFalse(panel.dialogue.isEmpty && panel.caption.isEmpty, "page \(page + 1) panel \(i + 1) has no text")
            }
        }
    }

    func testPageThatNeverGetsWrittenIsReported() async {
        struct Down: Error {}
        let result = await Comics.writePage(panelCount: 3) { _ in throw Down() }
        XCTAssertEqual(result.missing, [0, 1, 2])
        XCTAssertNotNil(result.error)
        var page = Comics.Page(layout: .three)
        for i in result.missing { page.panels[i].note = Comics.unwrittenNote(result.error) }
        XCTAssertEqual(Comics.unwrittenPages([page]), [0])
        XCTAssertGreaterThanOrEqual(Comics.scriptTokens(panelCount: 6), 6 * 100)
    }
}
