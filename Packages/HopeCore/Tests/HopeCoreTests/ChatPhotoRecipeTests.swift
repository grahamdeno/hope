import XCTest
@testable import HopeCore

final class ChatPhotoRecipeTests: XCTestCase {
    func testSwitchOffMatchesTodaysChatPhoto() {
        let scene = "SCENE_A with another woman, from the waist down"
        let request = "send me a pic"
        let shot = ImagePrompt.framing(request: request, scene: scene)
        let row = DirectorSheet.photoRow(scene: scene, request: request, framing: shot)
        let today = ImagePrompt.build(appearance: "LOOK_A", scene: scene, request: request, director: row)
        let off = ChatPhotoRecipe.outcome(appearance: "LOOK_A", scene: scene, request: request, enabled: false)
        XCTAssertEqual(off, today)
        // Today's framing still reads "from the waist" inside "from the waist down" as waist-up.
        XCTAssertEqual(shot, .waistUp)
        XCTAssertEqual(ImagePrompt.explicitFraming("from the waist down"), .waistUp)
    }

    func testSwitchOnDropsASecondWoman() {
        let scene = "in the kitchen with another woman, red dress"
        let request = "send a pic of you and her friend"
        let plan = ChatPhotoRecipe.plan(scene: scene, request: request)
        XCTAssertFalse(plan.withHim)
        XCTAssertEqual(plan.row.women, 1)
        XCTAssertEqual(plan.row.men, 0)
        XCTAssertFalse(plan.scene.lowercased().contains("woman"))
        XCTAssertFalse(plan.scene.lowercased().contains("friend"))
        XCTAssertFalse(plan.request.lowercased().contains("friend"))
        guard case .ok(let prompt, let negative) = ChatPhotoRecipe.outcome(
            appearance: "LOOK_A", scene: scene, request: request, enabled: true
        ) else { return XCTFail("refused") }
        XCTAssertTrue(prompt.hasPrefix(ImagePrompt.adultPrefix), prompt)
        XCTAssertFalse(prompt.lowercased().contains("another"))
        XCTAssertFalse(prompt.lowercased().contains("friend"))
        XCTAssertFalse(prompt.contains("adult man"))
        XCTAssertTrue(negative.contains("extra person"), negative)
        XCTAssertTrue(negative.contains("duplicate"), negative)
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(prompt), ImagePrompt.clipBudget)
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(negative), ImagePrompt.clipBudget)
    }

    func testYouAndMeIncludesAnAdultManAndSendMeDoesNot() {
        let alone = ChatPhotoRecipe.plan(scene: "SCENE_A, smiling at him", request: "send me a pic")
        XCTAssertFalse(alone.withHim)
        XCTAssertEqual(alone.row.people.count, 1)
        let couple = ChatPhotoRecipe.plan(scene: "on the couch", request: "you and me")
        XCTAssertTrue(couple.withHim)
        XCTAssertEqual(couple.row.people.map(\.gender), [.woman, .man])
        let us = ChatPhotoRecipe.plan(scene: "at the beach", request: "a photo of us")
        XCTAssertTrue(us.withHim)
        let named = ChatPhotoRecipe.plan(scene: "SCENE_A with a man beside her", request: nil)
        XCTAssertTrue(named.withHim)
        guard case .ok(let prompt, _) = ChatPhotoRecipe.outcome(
            appearance: "LOOK_A", scene: "on the couch", request: "you and me", enabled: true
        ) else { return XCTFail("refused") }
        XCTAssertTrue(prompt.hasPrefix("adult woman and adult man, two adults"), prompt)
        XCTAssertFalse(prompt.lowercased().contains("another woman"))
        // The man is him: his default look (skin tone only) when Settings has none, never a likeness.
        XCTAssertEqual(couple.row.people.last?.look, HisLook.defaultLook)
    }

    func testWaistDownIsNotWaistUp() {
        let down = ChatPhotoRecipe.plan(scene: "red skirt", request: "from the waist down")
        XCTAssertEqual(down.framing, .detail)
        XCTAssertEqual(down.part, "legs")
        let up = ChatPhotoRecipe.plan(scene: "blue sweater", request: "from the waist up")
        XCTAssertEqual(up.framing, .waistUp)
        let waist = ChatPhotoRecipe.plan(scene: "", request: "waist up")
        XCTAssertEqual(waist.framing, .waistUp)
        let bare = ChatPhotoRecipe.plan(scene: "", request: "from the waist")
        XCTAssertEqual(bare.framing, .waistUp)
        guard case .ok(let lower, _) = ChatPhotoRecipe.outcome(
            appearance: "LOOK_A", scene: "red skirt", request: "from the waist down", enabled: true
        ) else { return XCTFail("refused") }
        XCTAssertFalse(lower.lowercased().contains("waist up"), lower)
        XCTAssertTrue(lower.lowercased().contains("hips down") || lower.lowercased().contains("legs"), lower)
        guard case .ok(let upper, _) = ChatPhotoRecipe.outcome(
            appearance: "LOOK_A", scene: "blue sweater", request: "waist up", enabled: true
        ) else { return XCTFail("refused") }
        XCTAssertTrue(upper.lowercased().contains("waist up"), upper)
        XCTAssertFalse(upper.lowercased().contains("waist down"), upper)
    }

    func testRequestFramingWinsAndTheSceneCannotAddAnother() {
        let plan = ChatPhotoRecipe.plan(scene: "from the waist down, blue sweater, with another woman", request: "waist up in the kitchen")
        XCTAssertEqual(plan.framing, .waistUp)
        XCTAssertFalse(plan.scene.lowercased().contains("waist"))
        XCTAssertFalse(plan.scene.lowercased().contains("woman"))
        XCTAssertTrue(plan.scene.lowercased().contains("sweater"))
        guard case .ok(let prompt, _) = ChatPhotoRecipe.outcome(
            appearance: "LOOK_A", scene: plan.scene, request: "waist up in the kitchen", enabled: true
        ) else { return XCTFail("refused") }
        XCTAssertTrue(prompt.lowercased().contains("waist up"), prompt)
        XCTAssertFalse(prompt.lowercased().contains("from the waist down"), prompt)
        XCTAssertFalse(prompt.lowercased().contains("another"), prompt)
    }

    func testAMinorIsStillRefused() {
        XCTAssertEqual(
            ChatPhotoRecipe.outcome(appearance: "LOOK_A", scene: "a teen in a red dress", request: "full body", enabled: true),
            .refused
        )
        XCTAssertEqual(
            ChatPhotoRecipe.outcome(appearance: "LOOK_A", scene: "a teen in a red dress", request: "full body", enabled: false),
            .refused
        )
    }

    func testChatPhotoJudgeRedrawsOnceForCastOrABrokenBody() {
        let row = ChatPhotoRecipe.plan(scene: "SCENE_A", request: "full body").row
        let twoWomen = """
        AGES: 30, 31
        WOMEN: 2
        MEN: 0
        GARBLED: no
        """
        let verdict = ComicJudge.parse(twoWomen, row: row)
        XCTAssertEqual(verdict?.women, 2)
        guard case .redraw(let promoted) = ChatPhotoJudge.decide(verdict, row: row, attempt: 0) else {
            return XCTFail("expected a redraw")
        }
        XCTAssertEqual(promoted.emphasis, [.people])
        XCTAssertEqual(ChatPhotoJudge.decide(verdict, row: promoted, attempt: 1), .keep)
        let broken = ComicJudge.parse("WOMEN: 1\nMEN: 0\nGARBLED: yes", row: row)
        guard case .redraw(let again) = ChatPhotoJudge.decide(broken, row: row, attempt: 0) else {
            return XCTFail("expected a redraw for a broken body")
        }
        XCTAssertEqual(again.emphasis, [.garbled])
        let fine = ComicJudge.parse("WOMEN: 1\nMEN: 0\nGARBLED: no\nTEXT: yes\nCROPPED: yes", row: row)
        XCTAssertEqual(ChatPhotoJudge.decide(fine, row: row, attempt: 0), .keep)
        XCTAssertEqual(ChatPhotoJudge.decide(nil, row: row, attempt: 0), .keep)
        XCTAssertEqual(
            ChatPhotoJudge.decide(ComicJudge.parse("AGES: 16\nWOMEN: 1\nMEN: 0", row: row), row: row, attempt: 0),
            .discard
        )
    }

    func testAWorseRedrawIsNotTheOneKept() {
        let row = DirectorRow(people: [.her()])
        let extra = ComicJudge.parse("WOMEN: 2\nMEN: 0\nGARBLED: no", row: row)
        let worse = ComicJudge.parse("WOMEN: 2\nMEN: 0\nGARBLED: yes", row: row)
        let clean = ComicJudge.parse("WOMEN: 1\nMEN: 0\nGARBLED: no", row: row)
        XCTAssertFalse(ChatPhotoJudge.preferRedraw(first: extra, redraw: worse))
        XCTAssertTrue(ChatPhotoJudge.preferRedraw(first: extra, redraw: clean))
        XCTAssertTrue(ChatPhotoJudge.preferRedraw(first: extra, redraw: extra))
        XCTAssertFalse(ChatPhotoJudge.preferRedraw(first: extra, redraw: ComicJudge.parse("AGES: 15\nWOMEN: 1", row: row)))
        // Comics still redraw a man drawn as a woman; this chat check does not take that over.
        let comic = ComicJudge.parse("WOMEN: 2\nMEN: 0\nGARBLED: no", row: DirectorRow(people: [.her(), DirectorRow.Person(gender: .man)]))
        XCTAssertEqual(comic?.failures, [.gender])
    }

    func testNoChoiceAndLetItGoLeaveTheJudge() {
        let row = ChatPhotoRecipe.plan(scene: "SCENE_A", request: "full body").row
        let samples = [
            "WOMEN: 2\nMEN: 0\nGARBLED: no",
            "WOMEN: 1\nMEN: 0\nGARBLED: yes",
            "WOMEN: 1\nMEN: 0\nGARBLED: no",
            "AGES: 30\nWOMEN: 1\nMEN: 0",
            "AGES: 16\nWOMEN: 1\nMEN: 0",
            "AGES: young\nWOMEN: 1\nMEN: 0",
        ]
        for text in samples {
            let verdict = ComicJudge.parse(text, row: row)
            let judge = ChatPhotoJudge.decide(verdict, row: row, attempt: 0)
            let untouched = ChatPhotoReview.resolve(verdict: verdict, choice: nil, row: row, attempt: 0)
            let letGo = ChatPhotoReview.resolve(verdict: verdict, choice: .letGo, row: row, attempt: 0)
            XCTAssertEqual(letGo, untouched, text)
            switch judge {
            case .keep:
                XCTAssertEqual(untouched, .keepThis, text)
            case .discard:
                XCTAssertEqual(untouched, .discard, text)
            case .redraw(let promoted):
                XCTAssertEqual(untouched, .redraw(promoted), text)
            }
        }
    }

    func testKeepHoldsAQualityProblemAndNeverAMinor() {
        let row = ChatPhotoRecipe.plan(scene: "SCENE_A", request: "full body").row
        let extra = ComicJudge.parse("AGES: 30, 31\nWOMEN: 2\nMEN: 0\nGARBLED: no", row: row)
        XCTAssertTrue(ChatPhotoReview.offersKeep(extra))
        XCTAssertEqual(ChatPhotoReview.resolve(verdict: extra, choice: .keep, row: row, attempt: 0), .keepThis)
        let broken = ComicJudge.parse("WOMEN: 1\nMEN: 0\nGARBLED: yes", row: row)
        XCTAssertEqual(ChatPhotoReview.resolve(verdict: broken, choice: .keep, row: row, attempt: 0), .keepThis)
        let minor = ComicJudge.parse("AGES: 16\nWOMEN: 1\nMEN: 0", row: row)
        XCTAssertFalse(ChatPhotoReview.offersKeep(minor))
        XCTAssertEqual(ChatPhotoReview.resolve(verdict: minor, choice: .keep, row: row, attempt: 0), .discard)
        XCTAssertEqual(ChatPhotoReview.resolve(verdict: minor, choice: .letGo, row: row, attempt: 0), .discard)
        XCTAssertEqual(ChatPhotoReview.resolve(verdict: minor, choice: nil, row: row, attempt: 0), .discard)
        let young = ComicJudge.parse("AGES: young\nWOMEN: 1\nMEN: 0", row: row)
        XCTAssertFalse(ChatPhotoReview.offersKeep(young))
        XCTAssertEqual(ChatPhotoReview.resolve(verdict: young, choice: .keep, row: row, attempt: 0), .discard)
        // An answer that has not come back yet still offers Keep. The minor check is the answer's.
        XCTAssertTrue(ChatPhotoReview.offersKeep(nil))
    }

    func testKeepOnARedrawHoldsItUnlessItMayShowAMinor() {
        let row = DirectorRow(people: [.her()])
        let extra = ComicJudge.parse("WOMEN: 2\nMEN: 0\nGARBLED: no", row: row)
        let worse = ComicJudge.parse("WOMEN: 2\nMEN: 0\nGARBLED: yes", row: row)
        let minor = ComicJudge.parse("AGES: 15\nWOMEN: 1\nMEN: 0", row: row)
        XCTAssertFalse(ChatPhotoJudge.preferRedraw(first: extra, redraw: worse))
        XCTAssertTrue(ChatPhotoReview.preferShownRedraw(first: extra, redraw: worse, choice: .keep))
        XCTAssertFalse(ChatPhotoReview.preferShownRedraw(first: extra, redraw: worse, choice: .letGo))
        XCTAssertFalse(ChatPhotoReview.preferShownRedraw(first: extra, redraw: worse, choice: nil))
        XCTAssertFalse(ChatPhotoReview.preferShownRedraw(first: extra, redraw: minor, choice: .keep))
        XCTAssertFalse(ChatPhotoReview.offersKeep(minor))
    }
}
