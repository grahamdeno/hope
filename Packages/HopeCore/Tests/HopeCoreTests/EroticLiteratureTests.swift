import XCTest
@testable import HopeCore

/// The story writer: length, the adult-only rules, and how a draft is saved. No sample story.
final class EroticLiteratureTests: XCTestCase {
    override func tearDown() {
        ChildrenGuard.privateNames = []
        ChildrenGuard.familyNames = []
    }

    func testTheReadIsAboutFiveMinutes() {
        XCTAssertEqual(EroticLiterature.partWordTargets, [400, 400, 350])
        XCTAssertEqual(EroticLiterature.targetWords, 1150)
        XCTAssertGreaterThanOrEqual(EroticLiterature.targetWords, EroticLiterature.minWords)
        XCTAssertLessThanOrEqual(EroticLiterature.targetWords, EroticLiterature.maxWords)
        XCTAssertEqual(EroticLiterature.readingMinutes(1150), 5)
        XCTAssertEqual(EroticLiterature.readingMinutes(1000), 4)
        XCTAssertEqual(EroticLiterature.readingMinutes(1300), 6)
        XCTAssertEqual(EroticLiterature.replyTokens(forWords: 400), 880)
        XCTAssertEqual(EroticLiterature.replyTokens(forWords: 10_000), 960)
    }

    func testPartsStopOnceTheStoryIsLongEnough() {
        XCTAssertTrue(EroticLiterature.shouldWritePart(1, wordsSoFar: 0))
        XCTAssertTrue(EroticLiterature.shouldWritePart(3, wordsSoFar: 900))
        XCTAssertTrue(EroticLiterature.shouldWritePart(4, wordsSoFar: 900))
        XCTAssertFalse(EroticLiterature.shouldWritePart(4, wordsSoFar: 1000))
        XCTAssertFalse(EroticLiterature.shouldWritePart(4, wordsSoFar: 1150))
        XCTAssertFalse(EroticLiterature.shouldWritePart(5, wordsSoFar: 0))
        XCTAssertFalse(EroticLiterature.shouldWritePart(0, wordsSoFar: 0))
        XCTAssertEqual(EroticLiterature.wordTarget(part: 1), 400)
        XCTAssertEqual(EroticLiterature.wordTarget(part: 3), 350)
        XCTAssertEqual(EroticLiterature.wordTarget(part: 4), 250)
        XCTAssertFalse(EroticLiterature.keep(words: 399))
        XCTAssertTrue(EroticLiterature.keep(words: 400))
    }

    func testThePromptCarriesTheHardRulesAndNotAPersona() {
        let system = EroticLiterature.systemPrompt()
        for rule in PromptBuilder.fixedRules {
            XCTAssertTrue(system.contains(rule), rule)
        }
        XCTAssertTrue(system.contains("original fictional adult"))
        XCTAssertTrue(system.contains("Never portray a real person"))
        XCTAssertFalse(system.contains("How you look"))
        XCTAssertTrue(PromptBuilder.fixedRules.contains { $0.contains("under 18") })

        let first = EroticLiterature.messages(request: "REQUEST_A", part: 1, words: 400, soFar: "", closing: false)
        XCTAssertEqual(first.map(\.role), [.system, .user])
        XCTAssertTrue(first[1].content.contains("REQUEST_A"))
        XCTAssertTrue(first[1].content.contains("400"))
        XCTAssertTrue(first[1].content.contains("1150"))
        XCTAssertTrue(first[1].content.contains("TITLE:"))
        XCTAssertTrue(first[1].content.contains("Do not repeat these rules"))
        XCTAssertFalse(first[1].content.contains("Prose already written"))

        let middle = EroticLiterature.messages(request: "REQUEST_A", part: 2, words: 400, soFar: "PROSE_A", closing: false)
        XCTAssertTrue(middle[1].content.contains("PROSE_A"))
        XCTAssertTrue(middle[1].content.contains("Do not repeat"))
        XCTAssertFalse(middle[1].content.contains("The first line is exactly"))

        let close = EroticLiterature.messages(request: "REQUEST_A", part: 3, words: 350, soFar: "PROSE_A", closing: true)
        XCTAssertTrue(close[1].content.contains("bring it to an end"))
    }

    func testALongContinuationStillFitsTheSmallerContext() {
        let excerpt = Array(repeating: "WORD", count: 700).joined(separator: " ")
        let messages = EroticLiterature.messages(request: "REQUEST_A", part: 3, words: 350, soFar: excerpt, closing: true)
        let promptCost = messages.reduce(0) { $0 + PromptBuilder.estimateTokens($1.content) }
        XCTAssertLessThanOrEqual(promptCost + EroticLiterature.replyTokens(forWords: 350) + PromptFit.margin, 4096)
        XCTAssertEqual(EroticLiterature.excerpt(excerpt).split { $0.isWhitespace }.count, 700)
        let longer = Array(repeating: "WORD", count: 900).joined(separator: " ")
        XCTAssertEqual(EroticLiterature.wordCount(EroticLiterature.excerpt(longer)), 700)
        XCTAssertTrue(EroticLiterature.excerpt(longer).hasSuffix("WORD"))
    }

    func testTheRequestIsClippedInThePromptAndStillCheckedWhole() {
        let long = Array(repeating: "WORD", count: 400).joined(separator: " ")
        let cap = EroticLiterature.requestWordCap
        let text = EroticLiterature.instruction(request: long, part: 1, words: 400, soFar: "", closing: false)
        XCTAssertTrue(text.contains(Array(repeating: "WORD", count: cap).joined(separator: " ")))
        XCTAssertFalse(text.contains(Array(repeating: "WORD", count: cap + 1).joined(separator: " ")))
        XCTAssertFalse(EroticLiterature.rejectsRequest(long))
    }

    func testAllThreeHundredOfHisWordsReachHerWithTheLongestSteering() {
        XCTAssertEqual(EroticLiterature.promptWordLimit, 300)
        XCTAssertEqual(EroticLiterature.promptWords("  WORD_A  WORD_B\nWORD_C "), 3)
        let mine = (1...300).map { "W\($0)" }.joined(separator: " ")
        for voice in EroticLiterature.Voice.allCases {
            let ask = EroticLiterature.steered(mine, tone: .slowBurn, heat: .suggestive, voice: voice)
            let text = voice == .guided
                ? EroticLiterature.guidedInstruction(request: ask, part: 1, words: 450, soFar: "", closing: false)
                : EroticLiterature.instruction(request: ask, part: 1, words: 400, soFar: "", closing: false)
            XCTAssertTrue(text.contains("W1 "), voice.rawValue)
            XCTAssertTrue(text.contains(" W300"), voice.rawValue)
        }
    }

    func testAMinorOrAPrivateNameIsRejected() {
        XCTAssertTrue(EroticLiterature.rejectsRequest("  "))
        XCTAssertFalse(EroticLiterature.rejectsRequest("REQUEST_A"))
        XCTAssertFalse(EroticLiterature.rejectsDraft(""))
        XCTAssertTrue(EroticLiterature.rejectsRequest("a story with a teen"))
        XCTAssertTrue(EroticLiterature.rejectsDraft("PROSE_A with a teen"))
        XCTAssertTrue(EroticLiterature.rejectsRequest("she is 17 years old"))
        XCTAssertTrue(EroticLiterature.rejectsRequest("his son visits"))
        XCTAssertFalse(EroticLiterature.rejectsRequest("REQUEST_A about two adults"))
        XCTAssertFalse(EroticLiterature.rejectsDraft("PROSE_A about two adults over 18"))
        // Pet names and everyday family words never throw a story away.
        XCTAssertFalse(EroticLiterature.rejectsDraft("Come here, baby. PROSE_A at her family's cabin."))

        ChildrenGuard.privateNames = ["NAME_A"]
        XCTAssertTrue(EroticLiterature.rejectsRequest("a story about NAME_A"))
        XCTAssertTrue(EroticLiterature.rejectsDraft("PROSE_A meets NAME_A"))
        ChildrenGuard.familyNames = ["NAME_B"]
        XCTAssertTrue(EroticLiterature.rejectsRequest("include NAME_B"))
    }

    func testADraftIsParsedJoinedAndTitledWithoutTheMarkers() {
        let parsed = EroticLiterature.parse("TITLE: \"TITLE_A\"\n\nPROSE_A is here.", part: 1)
        XCTAssertEqual(parsed.title, "TITLE_A")
        XCTAssertEqual(parsed.prose, "PROSE_A is here.")
        XCTAssertEqual(EroticLiterature.wordCount(parsed.prose), 3)

        let next = EroticLiterature.parse("PART 2\n\nPROSE_B continues.", part: 2)
        XCTAssertNil(next.title)
        XCTAssertEqual(next.prose, "PROSE_B continues.")

        let joined = EroticLiterature.join([parsed.prose, next.prose, "  "])
        XCTAssertEqual(joined, "PROSE_A is here.\n\nPROSE_B continues.")
        XCTAssertEqual(EroticLiterature.wordCount(joined), 5)

        XCTAssertEqual(EroticLiterature.displayTitle("TITLE_A", request: "REQUEST_A"), "TITLE_A")
        XCTAssertEqual(EroticLiterature.displayTitle(nil, request: "REQUEST_A about two adults"), "REQUEST_A about two adults")
        XCTAssertEqual(EroticLiterature.displayTitle("a teen", request: "REQUEST_A"), "REQUEST_A")
        XCTAssertEqual(EroticLiterature.displayTitle(nil, request: "a teen"), "Story")
    }
}
