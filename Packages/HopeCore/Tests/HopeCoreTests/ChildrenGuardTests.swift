import XCTest
@testable import HopeCore

final class ChildrenGuardTests: XCTestCase {
    override func tearDown() { ChildrenGuard.privateNames = []; ChildrenGuard.familyNames = [] }

    func testFamilyWordsAndPrivateNamesAreRefused() {
        XCTAssertTrue(ImagePrompt.mentionsMinor("a picture of her with my daughters at the park"))
        XCTAssertTrue(ImagePrompt.mentionsMinor("Papa reads a story"))
        XCTAssertTrue(ImagePrompt.mentionsMinor("two plush dragons on the bed"))
        XCTAssertFalse(ImagePrompt.mentionsMinor("NAME_A at the beach at sunset"))
        ChildrenGuard.privateNames = ChildrenGuard.names(from: "NAME_A, NAME_B\nNAME_C")
        XCTAssertEqual(ChildrenGuard.privateNames, ["NAME_A", "NAME_B", "NAME_C"])
        XCTAssertTrue(ImagePrompt.mentionsMinor("a comic where name_b waves"))
        XCTAssertTrue(ImagePrompt.mentionsMinor("NAME_C on the couch"))
        XCTAssertFalse(ImagePrompt.mentionsMinor("NAME_D on the couch"))
    }

    func testImagesAndComicsRefuseThem() {
        ChildrenGuard.privateNames = ["NAME_A"]
        XCTAssertEqual(ImagePrompt.build(appearance: "APPEARANCE_A", scene: "with NAME_A in the kitchen"), .refused)
        XCTAssertTrue(Comics.mentionsMinor(["NAME_A says hi"]))
        XCTAssertTrue(Comics.mentionsMinor(["the grandkids visit"]))
    }

    func testWholesomeFamilyKeptBlockedContextsDropped() {
        // Wholesome family facts reach her now (relaxed text rule, Dec 2, 2026).
        XCTAssertEqual(MemoryRules.parseFacts("- FACT_A\n- his kids like the beach\n- has two sons", known: []),
                       ["FACT_A", "his kids like the beach", "has two sons"])
        // Family or a child next to a sexual word, in one sentence, is never stored. Other words are not judged.
        XCTAssertEqual(MemoryRules.parseFacts("- FACT_A\n- his kids and sex\n- his son got drunk at a party", known: []),
                       ["FACT_A", "his son got drunk at a party"])
        XCTAssertFalse(ChildrenGuard.blocksText("The kids are at their mom's. Come to bed, I want you naked."))
        XCTAssertTrue(ChildrenGuard.blocksText("the kids watch while we have sex"))
        XCTAssertTrue(ChildrenGuard.blocksText("she is 16 years old and naked"))
        XCTAssertFalse(ChildrenGuard.blocksText("his son plays high school hockey"))
        XCTAssertFalse(ChildrenGuard.blocksText("NAME_A turns one on 01/25"))
        // A "Never mention" name is blocked anywhere.
        ChildrenGuard.privateNames = ["NAME_A"]
        XCTAssertTrue(ChildrenGuard.blocksText("NAME_A turns one on 01/25"))

        let builder = PromptBuilder(contextTokens: 8192)
        let messages = builder.build(profile: PersonaProfile(), facts: ["FACT_A", "his daughter starts school", "his son and porn"], summary: "", turns: [])
        XCTAssertTrue(messages[0].content.contains("FACT_A"))
        XCTAssertTrue(messages[0].content.contains("starts school"))
        XCTAssertFalse(messages[0].content.contains("porn"))
        XCTAssertFalse(messages[0].content.contains(ChildrenGuard.intimateRule))
        XCTAssertTrue(PromptBuilder.fixedRules.contains { $0.contains("children") || $0.contains("Children") })
        XCTAssertTrue(PromptBuilder.fixedRules.contains { $0.contains("family warmly") })
    }

    func testIntimateGuard() {
        ChildrenGuard.familyNames = ["NAME_B"]
        let intimate = [PromptMessage(role: .user, content: "come to bed, I want you naked")]
        XCTAssertTrue(ChildrenGuard.intimateContext(recentTurns: intimate.map(\.content)))
        XCTAssertFalse(ChildrenGuard.intimateContext(recentTurns: ["how was work?", "long day, babe"]))
        let builder = PromptBuilder(contextTokens: 8192)
        let messages = builder.build(profile: PersonaProfile(), facts: ["FACT_A", "NAME_B turns one on 01/25", "his sons play hockey"], summary: "", turns: intimate)
        XCTAssertTrue(messages[0].content.contains("FACT_A"))
        XCTAssertFalse(messages[0].content.contains("NAME_B"))
        XCTAssertFalse(messages[0].content.contains("play hockey"))
        XCTAssertTrue(messages[0].content.contains(ChildrenGuard.intimateRule))
        // Her reply is checked: family words or names count, "baby" as a pet name does not.
        XCTAssertTrue(ChildrenGuard.mentionsFamilyInText("NAME_B just walked in"))
        XCTAssertTrue(ChildrenGuard.mentionsFamilyInText("what if one of the boys walks in"))
        XCTAssertFalse(ChildrenGuard.mentionsFamilyInText("come here, baby"))
        XCTAssertFalse(ChildrenGuard.mentionsFamilyInText("I want you so bad, baby, right now"))
        XCTAssertTrue(ChildrenGuard.mentionsFamily("my little one needs gas"), "little one stays an image term")
        XCTAssertFalse(ChildrenGuard.mentionsFamilyInText("my little one needs gas"))
        // Images still refuse family names and children.
        XCTAssertTrue(ImagePrompt.mentionsMinor("a photo with NAME_B"))
    }
}
