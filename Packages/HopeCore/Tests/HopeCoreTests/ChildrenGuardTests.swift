import XCTest
@testable import HopeCore

final class ChildrenGuardTests: XCTestCase {
    override func tearDown() { ChildrenGuard.privateNames = [] }

    func testFamilyWordsAndPrivateNamesAreRefused() {
        XCTAssertTrue(ChildrenGuard.mentions("a picture of her with my daughters at the park"))
        XCTAssertTrue(ChildrenGuard.mentions("Papa reads a story"))
        XCTAssertTrue(ChildrenGuard.mentions("two plush dragons on the bed"))
        XCTAssertFalse(ChildrenGuard.mentions("NAME_A at the beach at sunset"))
        ChildrenGuard.privateNames = ChildrenGuard.names(from: "NAME_A, NAME_B\nNAME_C")
        XCTAssertEqual(ChildrenGuard.privateNames, ["NAME_A", "NAME_B", "NAME_C"])
        XCTAssertTrue(ChildrenGuard.mentions("a comic where name_b waves"))
        XCTAssertTrue(ImagePrompt.mentionsMinor("NAME_C on the couch"))
        XCTAssertFalse(ChildrenGuard.mentions("NAME_D on the couch"))
    }

    func testImagesAndComicsRefuseThem() {
        ChildrenGuard.privateNames = ["NAME_A"]
        XCTAssertEqual(ImagePrompt.build(appearance: "APPEARANCE_A", scene: "with NAME_A in the kitchen"), .refused)
        XCTAssertTrue(Comics.mentionsMinor(["NAME_A says hi"]))
        XCTAssertTrue(Comics.mentionsMinor(["the grandkids visit"]))
    }

    func testNeverStoredOrRaised() {
        XCTAssertEqual(MemoryRules.parseFacts("- FACT_A\n- his kids like the beach\n- has two sons", known: []), ["FACT_A"])
        let builder = PromptBuilder(contextTokens: 8192)
        let messages = builder.build(profile: PersonaProfile(), facts: ["FACT_A", "his daughter starts school"], summary: "", turns: [])
        XCTAssertTrue(messages[0].content.contains("FACT_A"))
        XCTAssertFalse(messages[0].content.contains("starts school"))
        XCTAssertTrue(PromptBuilder.fixedRules.contains { $0.contains("children") })
    }
}
