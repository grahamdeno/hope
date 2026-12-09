import XCTest
@testable import HopeCore

/// Chat photo framing judged from his words and her FRAMING/VIEW/PEOPLE lines, and the man drawn as him.
final class PhotoFramingTests: XCTestCase {
    // MARK: Slots

    func testSlotsParseFromHerAnswer() {
        let slots = PhotoSlots.parse(lines: "FRAMING: chest up\nVIEW: from behind\nPEOPLE: me and him\nPHOTO: SCENE_A")
        XCTAssertEqual(slots.crop, .chestUp)
        XCTAssertEqual(slots.view, .behind)
        XCTAssertEqual(slots.withHim, true)
        let alone = PhotoSlots.parse(lines: "FRAMING: close-up of her hands\nVIEW: front\nPEOPLE: just me")
        XCTAssertEqual(alone.crop, .part)
        XCTAssertEqual(alone.part, "hands")
        XCTAssertEqual(alone.view, .front)
        XCTAssertEqual(alone.withHim, false)
        XCTAssertTrue(PhotoSlots.isSlotLine("FRAMING: waist up"))
        XCTAssertFalse(PhotoSlots.isSlotLine("PHOTO: SCENE_A"))
    }

    func testSlotsRoundTripThroughTheScene() {
        let slots = PhotoSlots(crop: .thighsUp, view: .side, withHim: true)
        let encoded = slots.encode(onto: "SCENE_A")
        XCTAssertTrue(encoded.hasPrefix("{"), encoded)
        let decoded = PhotoSlots.decode(encoded)
        XCTAssertEqual(decoded.slots, slots)
        XCTAssertEqual(decoded.scene, "SCENE_A")
        let part = PhotoSlots(crop: .part, part: "hands")
        XCTAssertEqual(PhotoSlots.decode(part.encode(onto: "SCENE_B")).slots, part)
    }

    func testNoSlotsLeavesTheSceneAlone() {
        XCTAssertEqual(PhotoSlots().encode(onto: "SCENE_A"), "SCENE_A")
        XCTAssertEqual(PhotoSlots.decode("SCENE_A").scene, "SCENE_A")
        XCTAssertEqual(PhotoSlots.decode("{NAME_A} SCENE_A").scene, "{NAME_A} SCENE_A")
    }

    func testPhotoReplyCarriesTheSlots() {
        let parsed = ImagePrompt.parsePhotoReply("FRAMING: waist down\nVIEW: from behind\nPEOPLE: me\nPHOTO: SCENE_A\nTEXT: CAPTION_A")
        let decoded = PhotoSlots.decode(parsed.scene)
        XCTAssertEqual(decoded.slots.crop, .waistDown)
        XCTAssertEqual(decoded.slots.view, .behind)
        XCTAssertEqual(decoded.slots.withHim, false)
        XCTAssertTrue(decoded.scene.contains("SCENE_A"), decoded.scene)
        XCTAssertFalse(decoded.scene.lowercased().contains("framing"), decoded.scene)
        XCTAssertEqual(parsed.caption, "CAPTION_A")
    }

    // MARK: Crop precedence

    func testNothingNamedIsThighsUpNeverFullBody() {
        let plan = ChatPhotoRecipe.plan(scene: "SCENE_A", request: "send me a pic")
        XCTAssertEqual(plan.shot.crop, .thighsUp)
        XCTAssertEqual(plan.framing, .waistUp)
        XCTAssertEqual(plan.shot.view, .front)
    }

    func testHisWordsBeatHerSlotsBeatHerScene() {
        let slotted = PhotoSlots(crop: .chestUp).encode(onto: "SCENE_A, full body")
        XCTAssertEqual(ChatPhotoRecipe.plan(scene: slotted, request: "send me a pic").shot.crop, .chestUp)
        XCTAssertEqual(ChatPhotoRecipe.plan(scene: slotted, request: "full body pic").shot.crop, .fullBody)
        // Her scene or her FRAMING line alone never makes a full-body shot; only his words do.
        XCTAssertEqual(ChatPhotoRecipe.plan(scene: "SCENE_A, full body", request: nil).shot.crop, .thighsUp)
        let herFull = PhotoSlots(crop: .fullBody).encode(onto: "SCENE_A")
        XCTAssertEqual(ChatPhotoRecipe.plan(scene: herFull, request: "send me a pic").shot.crop, .thighsUp)
        XCTAssertEqual(ChatPhotoRecipe.plan(scene: herFull, request: "a full body pic").shot.crop, .fullBody)
        XCTAssertEqual(ImageShape.automatic(request: nil, scene: "SCENE_A", framing: .waistUp), .square)
    }

    func testHerSceneAloneNeverMakesAHeadshot() {
        let plan = ChatPhotoRecipe.plan(scene: "SCENE_A, close-up", request: "send me a pic")
        XCTAssertEqual(plan.shot.crop, .chestUp)
        let asked = ChatPhotoRecipe.plan(scene: "SCENE_A", request: "a close-up")
        XCTAssertEqual(asked.shot.crop, .closeUp)
    }

    func testViewFromHisWordsThenHerSlot() {
        XCTAssertEqual(ChatPhotoRecipe.plan(scene: "SCENE_A", request: "from behind").shot.view, .behind)
        let slotted = PhotoSlots(view: .side).encode(onto: "SCENE_A")
        XCTAssertEqual(ChatPhotoRecipe.plan(scene: slotted, request: "send me a pic").shot.view, .side)
        XCTAssertEqual(ChatPhotoRecipe.plan(scene: slotted, request: "from behind").shot.view, .behind)
    }

    func testPeopleSlotBringsHimIn() {
        let slotted = PhotoSlots(withHim: true).encode(onto: "SCENE_A")
        let plan = ChatPhotoRecipe.plan(scene: slotted, request: "send me a pic")
        XCTAssertTrue(plan.withHim)
        XCTAssertEqual(plan.row.people.map(\.gender), [.woman, .man])
        XCTAssertFalse(ChatPhotoRecipe.plan(scene: "SCENE_A", request: "send me a pic").withHim)
    }

    // MARK: Prompt

    func testDefaultPromptIsCloseWithWideShotsNegated() {
        guard case .ok(let prompt, let negative) = ChatPhotoRecipe.outcome(
            appearance: "LOOK_A", scene: "SCENE_A", request: "send me a pic", enabled: true
        ) else { return XCTFail("refused") }
        XCTAssertTrue(prompt.hasPrefix(ImagePrompt.adultPrefix), prompt)
        XCTAssertTrue(prompt.contains("cowboy shot"), prompt)
        XCTAssertFalse(prompt.contains("full body"), prompt)
        XCTAssertFalse(prompt.contains("wide shot"), prompt)
        XCTAssertTrue(negative.contains("wide shot"), negative)
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(prompt), ImagePrompt.clipBudget)
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(negative), ImagePrompt.clipBudget)
    }

    func testRearViewTagIsInThePrompt() {
        guard case .ok(let prompt, _) = ChatPhotoRecipe.outcome(
            appearance: "LOOK_A", scene: "SCENE_A", request: "a pic from behind", enabled: true
        ) else { return XCTFail("refused") }
        XCTAssertTrue(prompt.contains("from behind"), prompt)
    }

    func testHisLookGoesToTheManWithTheCoupleTag() {
        let plan = ChatPhotoRecipe.plan(scene: "on the couch", request: "you and me", hisLook: "HIS_A, HIS_B")
        XCTAssertEqual(plan.row.people.last?.look, "white man, HIS_A, HIS_B")
        guard case .ok(let prompt, _) = ChatPhotoRecipe.outcome(
            appearance: "LOOK_A", scene: "on the couch", request: "you and me", enabled: true,
            illustrated: true, trigger: "NAME_A", hisLook: "HIS_A, HIS_B"
        ) else { return XCTFail("refused") }
        XCTAssertTrue(prompt.contains("HIS_A"), prompt)
        XCTAssertTrue(prompt.contains("couple"), prompt)
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(prompt), ImagePrompt.clipBudget)
        // Alone, his look is never used.
        guard case .ok(let solo, _) = ChatPhotoRecipe.outcome(
            appearance: "LOOK_A", scene: "SCENE_A", request: "send me a pic", enabled: true, hisLook: "HIS_A"
        ) else { return XCTFail("refused") }
        XCTAssertFalse(solo.contains("HIS_A"), solo)
    }

    func testHisLookNamingAMinorIsRefused() {
        let made = ChatPhotoRecipe.outcome(
            appearance: "LOOK_A", scene: "on the couch", request: "you and me", enabled: true, hisLook: "HIS_A, teen"
        )
        XCTAssertEqual(made, .refused)
    }

    // MARK: Continuity

    func testFollowOnKeepsTheSlotBlockFirst() {
        let previous = SceneState(scene: "SCENE_A, in a kitchen", request: "", framing: "waist up", style: "",
                                  seed: 1, width: 768, height: 1024, model: "")
        let scene = PhotoSlots(crop: .chestUp, view: .behind).encode(onto: "SCENE_B")
        let merged = PhotoContinuity.merge(previous: previous, scene: scene, request: "another")
        let decoded = PhotoSlots.decode(merged)
        XCTAssertEqual(decoded.slots.crop, .chestUp)
        XCTAssertEqual(decoded.slots.view, .behind)
        XCTAssertTrue(decoded.scene.hasPrefix("SCENE_B"), decoded.scene)
    }

    // MARK: Studio text and style room

    func testStudioTextIsUsedOnce() {
        let text = "SCENE_A, waist up, from behind"
        let plan = ChatPhotoRecipe.plan(scene: text, request: text)
        XCTAssertEqual(plan.request, "")
        XCTAssertTrue(plan.scene.contains("SCENE_A"), plan.scene)
        XCTAssertEqual(plan.shot.crop, .waistUp)
        XCTAssertEqual(plan.shot.view, .behind)
        guard case .ok(let prompt, _) = ChatPhotoRecipe.outcome(appearance: "LOOK_A", scene: text, request: text, enabled: true) else {
            return XCTFail("refused")
        }
        XCTAssertEqual(prompt.components(separatedBy: "SCENE_A").count - 1, 1, prompt)
    }

    func testQualityTagsSurviveALongScene() {
        let long = (1...40).map { "WORD\($0)" }.joined(separator: " ")
        for illustrated in [true, false] {
            guard case .ok(let prompt, _) = ChatPhotoRecipe.outcome(
                appearance: "LOOK_A", scene: long, request: "send me a pic", enabled: true, illustrated: illustrated,
                trigger: illustrated ? "NAME_A" : nil
            ) else { return XCTFail("refused") }
            let style = illustrated ? ImagePrompt.illustratedStyle : ImagePrompt.painterlyStyle
            XCTAssertTrue(prompt.hasSuffix(style), prompt)
            XCTAssertLessThanOrEqual(ImagePrompt.clipCount(prompt), ImagePrompt.clipBudget)
            if illustrated { XCTAssertFalse(prompt.contains("semi-realistic"), prompt) }
        }
    }

    // MARK: Close-ups of one part

    func testCloseUpOfAnyNamedPartIsAPartShot() {
        let plan = ChatPhotoRecipe.plan(scene: "", request: "close-up of your PARTWORD in the kitchen")
        XCTAssertEqual(plan.shot.crop, .part)
        XCTAssertEqual(plan.shot.part, "partword")
        XCTAssertEqual(ChatPhotoRecipe.plan(scene: "", request: "zoom in on your hands").shot.crop, .part)
        XCTAssertEqual(ChatPhotoRecipe.plan(scene: "", request: "a close-up of your smile").shot.crop, .closeUp)
        guard case .ok(let prompt, let negative) = ChatPhotoRecipe.outcome(
            appearance: "LOOK_A", scene: "close-up of your PARTWORD", request: "close-up of your PARTWORD", enabled: true,
            illustrated: true, trigger: "NAME_T"
        ) else { return XCTFail("refused") }
        for tag in ["close-up", "partword focus", "head out of frame"] { XCTAssertTrue(prompt.contains(tag), "\(tag): \(prompt)") }
        XCTAssertTrue(negative.contains("face focus"), negative)
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(prompt), ImagePrompt.clipBudget)
    }

    func testTypedFocusTagsPickThePart() {
        // Studio captions pass his typed tags as both the request and the scene.
        let tags = "close-up, lips focus, head out of frame, red lipstick, soft light, detailed skin"
        let plan = ChatPhotoRecipe.plan(scene: tags, request: tags)
        XCTAssertEqual(plan.shot.crop, .part)
        XCTAssertEqual(plan.shot.part, "lips")
        XCTAssertFalse(plan.scene.contains("head out of frame"), plan.scene)
        XCTAssertFalse(plan.scene.contains("lips focus"), plan.scene)
        XCTAssertTrue(plan.scene.contains("red lipstick"), plan.scene)
        guard case .ok(let prompt, let negative) = ChatPhotoRecipe.outcome(
            appearance: "LOOK_A", scene: tags, request: tags, enabled: true, illustrated: true, trigger: "NAME_T"
        ) else { return XCTFail("refused") }
        for tag in ["close-up", "lips", "eyes out of frame", "lower face", "red lipstick"] {
            XCTAssertTrue(prompt.contains(tag), "\(tag): \(prompt)")
        }
        XCTAssertFalse(prompt.contains("head out of frame"), prompt)
        XCTAssertTrue(negative.contains("face focus"), negative)
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(prompt), ImagePrompt.clipBudget)

        XCTAssertEqual(ChatPhotoRecipe.plan(scene: "", request: "hand focus, ring, soft light").shot.part, "hand")
        XCTAssertEqual(ChatPhotoRecipe.plan(scene: "", request: "close-up, PARTWORD focus", extraParts: ["partwords"]).shot.part, "partwords")
        XCTAssertEqual(ChatPhotoRecipe.plan(scene: "", request: "close-up of your mouth").shot.part, "mouth")
        // Soft focus and sharp focus aren't parts.
        XCTAssertEqual(ChatPhotoRecipe.plan(scene: "", request: "close-up, soft focus, sharp focus").shot.crop, .closeUp)
    }

    func testKneeFocusAndHisOutfitWordsSurvive() {
        let longLook = (1...20).map { "LOOK_\($0)" }.joined(separator: ", ")
        let tags = "close-up, knee focus, leg, head out of frame, kitchen, skirt, tank top"
        let plan = ChatPhotoRecipe.plan(scene: tags, request: tags)
        XCTAssertEqual(plan.shot.crop, .part)
        XCTAssertEqual(plan.shot.part, "knee")
        guard case .ok(let prompt, _) = ChatPhotoRecipe.outcome(
            appearance: longLook, scene: tags, request: tags, enabled: true, illustrated: true, trigger: "NAME_T"
        ) else { return XCTFail("refused") }
        for tag in ["close-up", "knee focus", "head out of frame", "kitchen", "skirt", "tank top"] {
            XCTAssertTrue(prompt.contains(tag), "\(tag): \(prompt)")
        }
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(prompt), ImagePrompt.clipBudget)
        // A waist-up caption keeps his outfit words even with a long look.
        let plain = "in the kitchen, skirt, tank top, leaning on the counter"
        guard case .ok(let other, _) = ChatPhotoRecipe.outcome(
            appearance: longLook, scene: plain, request: plain, enabled: true, illustrated: true, trigger: "NAME_T"
        ) else { return XCTFail("refused") }
        XCTAssertTrue(other.contains("tank top"), other)
        // His third try's wording: "close-up of knee", "focus on Knee", "wearing a ...".
        let worded = "close-up of knee, focus on Knee, 1leg, head out of frame, in the kitchen, wearing a skirt, wearing a tank top"
        let wordedPlan = ChatPhotoRecipe.plan(scene: worded, request: worded)
        XCTAssertEqual(wordedPlan.shot.crop, .part)
        XCTAssertEqual(wordedPlan.shot.part, "knee")
        XCTAssertFalse(wordedPlan.scene.lowercased().contains("focus on"), wordedPlan.scene)
        XCTAssertFalse(wordedPlan.scene.lowercased().contains("of knee"), wordedPlan.scene)
        guard case .ok(let wordedPrompt, _) = ChatPhotoRecipe.outcome(
            appearance: longLook, scene: worded, request: worded, enabled: true, illustrated: true, trigger: "NAME_T"
        ) else { return XCTFail("refused") }
        for tag in ["knee focus", "head out of frame", "kitchen", "skirt", "tank top"] {
            XCTAssertTrue(wordedPrompt.contains(tag), "\(tag): \(wordedPrompt)")
        }
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(wordedPrompt), ImagePrompt.clipBudget)
        // "On her knees" is a pose, not a knee close-up.
        XCTAssertNotEqual(ChatPhotoRecipe.plan(scene: "", request: "kneeling on your knees by the bed").shot.crop, .part)
    }

    func testFocusTagsAreTheTrainedSingulars() {
        XCTAssertEqual(DetailFraming.focusTag("feet"), "foot focus")
        XCTAssertEqual(DetailFraming.focusTag("hands"), "hand focus")
        XCTAssertTrue(DetailFraming.keywords(part: "legs").hasPrefix("close-up, leg focus"))
    }
}
