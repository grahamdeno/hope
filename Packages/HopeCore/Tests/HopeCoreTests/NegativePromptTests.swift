import XCTest
@testable import HopeCore

/// The negative prompt is built in fixed slots (minor terms, who is in the frame, core quality, framing,
/// the rest), so the quality and anatomy terms are no longer what CLIP's 77-token cut drops.
/// Placeholder tokens only.
final class NegativePromptTests: XCTestCase {
    private let minorPrefix = "child, children, kid, teen, teenager, minor, underage, young-looking, childlike, baby face"

    private func chatPhoto(illustrated: Bool, request: String = "send me a pic", scene: String = "full body, SCENE_A") -> String {
        guard case .ok(_, let negative) = ChatPhotoRecipe.outcome(
            appearance: illustrated ? CharacterModel.look : "LOOK_A", scene: scene, request: request, enabled: true,
            illustrated: illustrated, trigger: illustrated ? CharacterModel.trigger : nil
        ) else {
            XCTFail("refused")
            return ""
        }
        return negative
    }

    func testIllustratedChatPhotoKeepsQualityAndCountTerms() {
        let negative = chatPhoto(illustrated: true)
        XCTAssertTrue(negative.hasPrefix(minorPrefix + ", chibi, youthful, school uniform"), negative)
        for term in ["2girls", "multiple girls", "duplicate", "worst quality", "low quality", "bad anatomy", "bad hands", "wide shot"] {
            XCTAssertTrue(negative.contains(term), "\(term) missing: \(negative)")
        }
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(negative), ImagePrompt.clipBudget)
    }

    func testPhotoModelChatPhotoKeepsQualityAndCountTerms() {
        let negative = chatPhoto(illustrated: false)
        XCTAssertTrue(negative.hasPrefix(minorPrefix), negative)
        for term in ["extra person", "duplicate", "bad anatomy", "bad hands", "low quality", "blurry"] {
            XCTAssertTrue(negative.contains(term), "\(term) missing: \(negative)")
        }
        // Photo models weren't trained on the booru count tags, so they spend no tokens on them.
        for term in ["2girls", "multiple girls", "1boy"] {
            XCTAssertFalse(negative.contains(term), "\(term) should not be there: \(negative)")
        }
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(negative), ImagePrompt.clipBudget)
    }

    func testTheCountComesBeforeQualityAndQualityBeforeFraming() {
        let negative = chatPhoto(illustrated: true)
        let count = negative.range(of: "2girls")!.lowerBound
        let quality = negative.range(of: "worst quality")!.lowerBound
        // Her scene's "full body" no longer makes a full-body shot, so the framing terms push away wide shots.
        let framing = negative.range(of: "wide shot")!.lowerBound
        XCTAssertLessThan(count, quality, negative)
        XCTAssertLessThan(quality, framing, negative)
    }

    func testHerAloneSpendsNoTokensOnScaleOrSpeechBubbles() {
        let terms = DirectorSheet.negativeTerms(DirectorRow(people: [.her()]))
        for term in ["size difference", "giantess", "miniature person", "speech bubble"] {
            XCTAssertFalse(terms.contains(term), "\(term) should not be there: \(terms)")
        }
        XCTAssertEqual(Array(terms.prefix(2)), ["2girls", "multiple girls"])
        // Comic panels keep the speech bubble term.
        XCTAssertTrue(DirectorSheet.negativeTerms(DirectorRow(people: [.her()]), holdOrdinary: true).contains("speech bubble"))
    }

    func testTwoPeopleKeepTheScaleTerms() {
        let row = DirectorRow(people: [.her(side: .left), DirectorRow.Person(gender: .man, side: .right)])
        let negative = ImagePrompt.negative(for: .fullBody, illustrated: true, director: DirectorSheet.negativeTerms(row))
        for term in ["2girls", "size difference", "giantess", "miniature person", "worst quality"] {
            XCTAssertTrue(negative.contains(term), "\(term) missing: \(negative)")
        }
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(negative), ImagePrompt.clipBudget)
    }

    func testTheComicLookNegativeFitsInsideTheBudget() {
        let negative = ImagePrompt.negative(for: .closeUp, illustrated: true, style: Comics.Look.negativeTerms)
        XCTAssertTrue(negative.hasPrefix(minorPrefix), negative)
        XCTAssertTrue(negative.contains("photorealistic"), negative)
        XCTAssertTrue(negative.contains("worst quality"), negative)
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(negative), ImagePrompt.clipBudget)
    }

    func testAComicPanelNegativeStaysWithinBudget() {
        let row = DirectorRow(people: [.her()], camera: .init(shot: .waistUp), action: "ACTION_A")
        guard case .ok(_, let negative) = ImagePrompt.build(
            appearance: CharacterModel.look, scene: "SCENE_A", illustrated: true,
            styleOverride: ImagePrompt.illustratedStyle + ", " + Comics.Look.styleTags, sceneFirst: true,
            director: row, trigger: CharacterModel.trigger, styleNegative: Comics.Look.negativeTerms
        ) else { return XCTFail("refused") }
        XCTAssertTrue(negative.hasPrefix(minorPrefix), negative)
        XCTAssertTrue(negative.contains("worst quality"), negative)
        XCTAssertTrue(negative.contains("1boy"), negative)
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(negative), ImagePrompt.clipBudget)
    }

    func testCountTermsAreRecognized() {
        for term in ["2girls", "1boy", "6+girls", "multiple girls", "extra person", "solo", "female", "giantess"] {
            XCTAssertTrue(ImagePrompt.isCountTerm(term), term)
        }
        for term in ["cropped", "text", "speech bubble", "bad anatomy"] {
            XCTAssertFalse(ImagePrompt.isCountTerm(term), term)
        }
    }

    // MARK: Clothes he named stay on

    func testClothesHeNamedKeepUndressedWordsInTheNegative() {
        XCTAssertTrue(ImagePrompt.clothesStayOn(request: "full body photo of you standing in jeans and a white t-shirt"))
        let negative = chatPhoto(illustrated: false, request: "full body photo of you standing in jeans and a white t-shirt")
        XCTAssertTrue(negative.hasPrefix(minorPrefix), negative)
        XCTAssertTrue(negative.contains("nude"), negative)
        XCTAssertTrue(negative.contains("topless"), negative)
        XCTAssertTrue(negative.contains("bottomless"), negative)
        // The undressed words come before the anatomy terms, and the anatomy terms still fit.
        let nude = negative.range(of: "nude")!.lowerBound
        let anatomy = negative.range(of: "bad anatomy")!.lowerBound
        XCTAssertLessThan(nude, anatomy)
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(negative), ImagePrompt.clipBudget)
    }

    func testNoClothesOrUndressedAskAddsNothing() {
        XCTAssertFalse(ImagePrompt.clothesStayOn(request: "send me a pic"))
        XCTAssertFalse(ImagePrompt.clothesStayOn(request: "photo of you wearing nothing"))
        XCTAssertFalse(ImagePrompt.clothesStayOn(request: "photo of you in lingerie"))
        XCTAssertFalse(ImagePrompt.clothesStayOn(request: "topless photo in jeans"))
        XCTAssertFalse(chatPhoto(illustrated: false, request: "send me a pic").contains("bottomless"))
    }
}
