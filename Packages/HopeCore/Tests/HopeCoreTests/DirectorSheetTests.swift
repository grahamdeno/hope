import XCTest
@testable import HopeCore

/// The director sheet (t225u-t228u): who is in the frame leads every prompt, people share a scale,
/// panels don't repeat, and the comic judge redraws once. Placeholder tokens only.
final class DirectorSheetTests: XCTestCase {
    let style = ImagePrompt.illustratedStyle + ", " + Comics.Look.styleTags
    let man = DirectorRow.Person(gender: .man, look: "LOOK_B1, LOOK_B2", side: .right)

    private func directed(_ row: DirectorRow, trigger: String? = CharacterModel.trigger, look: String = CharacterModel.look) -> (String, String) {
        guard case .ok(let prompt, let negative) = ImagePrompt.build(appearance: look, scene: "SCENE_A", illustrated: true,
                                                                     styleOverride: style, sceneFirst: true,
                                                                     director: row, trigger: trigger) else {
            XCTFail("refused")
            return ("", "")
        }
        return (prompt, negative)
    }

    func testHerAloneLeadsWithHerTriggerAndAnAdultMarker() {
        let row = DirectorRow(people: [.her()], camera: .init(shot: .waistUp), action: "ACTION_A")
        let (prompt, negative) = directed(row)
        XCTAssertTrue(prompt.hasPrefix("hopechar, 1girl, solo, adult woman"), prompt)
        XCTAssertTrue(prompt.contains("ACTION_A"), prompt)
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(prompt), ImagePrompt.clipBudget)
        XCTAssertTrue(negative.hasPrefix("child, children, kid, teen"), negative)
        XCTAssertTrue(negative.contains("1boy"), negative)
        // Her trigger isn't repeated by her trained look.
        XCTAssertEqual(prompt.components(separatedBy: "hopechar").count, 2, prompt)
    }

    func testTheManAloneIsNeverOpenedAsAWoman() {
        let row = DirectorRow(people: [DirectorRow.Person(gender: .man, look: "LOOK_B1")], action: "ACTION_B")
        let (prompt, negative) = directed(row)
        XCTAssertTrue(prompt.hasPrefix("1boy, solo, adult man"), prompt)
        XCTAssertFalse(prompt.contains("adult woman"), prompt)
        XCTAssertFalse(prompt.contains("1girl"), prompt)
        XCTAssertFalse(prompt.contains("hopechar"), prompt)
        XCTAssertTrue(prompt.contains("LOOK_B1"), prompt)
        XCTAssertTrue(negative.hasPrefix("child"), negative)
        XCTAssertTrue(negative.contains("1girl"), negative)
    }

    func testBothShareTheScaleAndTheMinorTermsStayFirst() {
        let row = DirectorRow(people: [.her(side: .left), man], camera: .init(shot: .fullBody),
                              setting: .init(place: "PLACE_A", time: "morning", lighting: "bright daylight"), action: "ACTION_C")
        let (prompt, negative) = directed(row)
        XCTAssertTrue(prompt.hasPrefix("hopechar, 1girl, 1boy, adult"), prompt)
        for tag in ["woman on left", "man on right", "side by side", "same size", "full body", "eye level", "ACTION_C", "PLACE_A"] {
            XCTAssertTrue(prompt.contains(tag), "\(tag) missing: \(prompt)")
        }
        XCTAssertFalse(prompt.contains("same scale"), prompt)
        XCTAssertFalse(prompt.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.contains("scale"), prompt)
        XCTAssertLessThan(prompt.range(of: "same size")!.lowerBound, prompt.range(of: "full body")!.lowerBound)
        XCTAssertLessThan(prompt.range(of: "ACTION_C")!.lowerBound, prompt.range(of: "PLACE_A")!.lowerBound)
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(prompt), ImagePrompt.clipBudget)
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(negative), ImagePrompt.clipBudget)
        XCTAssertTrue(negative.hasPrefix("child, children, kid, teen, teenager, minor, underage"), negative)
        for term in ["size difference", "giantess", "miniature person", "2girls", "extra person"] {
            XCTAssertTrue(negative.contains(term), "\(term) missing: \(negative)")
        }
    }

    func testEveryCastOpeningHasAnAdultMarker() {
        let casts: [[DirectorRow.Person]] = [[.her()], [man], [.her(), man], [.her(), man, man], [], [man, man]]
        for people in casts {
            for illustrated in [true, false] {
                let tags = DirectorSheet.castTags(DirectorRow(people: people), illustrated: illustrated, trigger: "hopechar")
                XCTAssertTrue(tags.contains { $0.contains("adult") }, "\(tags)")
            }
        }
        // A photo model's opening for her alone is the same as always.
        XCTAssertEqual(DirectorSheet.castTags(DirectorRow(), illustrated: false).joined(separator: ", "), ImagePrompt.adultPrefix)
    }

    func testToneCuesCarryTheChargeAndStayInBudget() {
        let long = Array(repeating: "ACTIONWORD", count: 40).joined(separator: " ")
        let row = DirectorRow(people: [.her(side: .left), man], action: long,
                              tone: .init(charge: .sensual, cues: ["CUE_A", "CUE_B"]))
        let (prompt, _) = directed(row)
        XCTAssertTrue(prompt.contains("CUE_A"), prompt)
        XCTAssertTrue(prompt.contains("sensual"), prompt)
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(prompt), ImagePrompt.clipBudget)
        // An ordinary scene keeps the charge out.
        let (plain, plainNegative) = directed(DirectorRow(people: [.her()], action: "ACTION_A"))
        XCTAssertFalse(plain.contains("sensual"))
        XCTAssertTrue(plainNegative.contains("suggestive"), plainNegative)
    }

    func testRowTextMentioningAMinorIsRefused() {
        let row = DirectorRow(people: [.her()], action: "ACTION_A with a child")
        XCTAssertEqual(ImagePrompt.build(appearance: "", scene: "SCENE_A", illustrated: true, sceneFirst: true, director: row), .refused)
        let cues = DirectorRow(people: [.her()], tone: .init(charge: .romantic, cues: ["teen"]))
        XCTAssertEqual(ImagePrompt.build(appearance: "", scene: "SCENE_A", director: cues), .refused)
    }

    // MARK: Comic rows

    func testScriptDirectionBecomesARowWithTheMansGender() {
        let text = """
        PANEL 1 | FRAMING: full-body | SCENE: NAME_A and NAME_B meet at PLACE_A | PEOPLE: you, NAME_B | PLACEMENT: you on the left, NAME_B on the right | CAMERA: low angle | SETTING: PLACE_A, morning, bright daylight | ACTION: NAME_B hands NAME_A OBJECT_A, both smiling | CHANGE: wider than before | TONE: romantic; CUE_A, CUE_B | NOT: OBJECT_B | SPEAKER: none | DIALOGUE: none | CAPTION: none
        """
        let panels = Comics.parseScript(text)
        XCTAssertEqual(panels.count, 1)
        let other = Comics.Character(name: "NAME_B", look: "LOOK_B1", gender: .man)
        let row = DirectorSheet.panelRow(panels[0], others: [other], herName: "NAME_A")
        XCTAssertEqual(row.people.map(\.gender), [.woman, .man])
        XCTAssertEqual(row.people.map(\.isHer), [true, false])
        XCTAssertEqual(row.people.map(\.side), [.left, .right])
        XCTAssertEqual(row.camera.shot, .fullBody)
        XCTAssertEqual(row.camera.angle, .low)
        XCTAssertEqual(row.setting.time, "morning")
        XCTAssertEqual(row.setting.lighting, "bright daylight")
        XCTAssertEqual(row.tone.charge, .romantic)
        XCTAssertEqual(row.tone.cues, ["CUE_A", "CUE_B"])
        XCTAssertEqual(row.mustNotShow, ["OBJECT_B"])
        XCTAssertFalse(row.action.contains("NAME_B"), row.action)
        XCTAssertTrue(row.action.contains("the man"), row.action)
        XCTAssertTrue(row.sameScale)
    }

    func testAHandRewrittenSceneDropsTheOldDirection() {
        var panel = Comics.parseScript("PANEL 1 | FRAMING: waist-up | SCENE: SCENE_A | PEOPLE: you | ACTION: ACTION_A | TONE: romantic").first!
        XCTAssertEqual(DirectorSheet.panelRow(panel, others: [], herName: "").action, "ACTION_A")
        panel.scene = "SCENE_B she waits"
        let row = DirectorSheet.panelRow(panel, others: [], herName: "")
        XCTAssertEqual(row.action, "SCENE_B she waits")
        XCTAssertEqual(row.tone.charge, .ordinary)
    }

    func testOldPanelsWithoutDirectionStillGetARow() {
        let other = Comics.Character(name: "NAME_B", look: "LOOK_B1")
        // She stars in every comic: a panel that only names someone else still has her in it.
        let row = DirectorSheet.panelRow(Comics.Panel(scene: "NAME_B waits at PLACE_A", framing: .waistUp), others: [other], herName: "NAME_A")
        XCTAssertEqual(row.people.map(\.isHer), [true, false])
        XCTAssertTrue(row.hasHer)
        let both = DirectorSheet.panelRow(Comics.Panel(scene: "NAME_A and NAME_B at PLACE_A"), others: [other], herName: "NAME_A")
        XCTAssertEqual(both.people.count, 2)
        let her = DirectorSheet.panelRow(Comics.Panel(scene: "she reads at PLACE_A"), others: [other], herName: "NAME_A")
        XCTAssertEqual(her.people.map(\.isHer), [true])
    }

    func testEveryPanelHasHerEvenWhenThePeopleFieldLeavesHerOut() {
        let other = Comics.Character(name: "NAME_B", look: "LOOK_B1", gender: .man)
        let text = "PANEL 1 | FRAMING: wide | SCENE: NAME_B stands at PLACE_A | PEOPLE: NAME_B | ACTION: NAME_B waits | TONE: ordinary"
        let row = DirectorSheet.panelRow(Comics.parseScript(text)[0], others: [other], herName: "NAME_A")
        XCTAssertEqual(row.people.first?.isHer, true)
        XCTAssertEqual(row.people.filter(\.isHer).count, 1)
        XCTAssertEqual(row.women, 1)
        XCTAssertEqual(row.men, 1)
        let empty = DirectorSheet.panelRow(Comics.Panel(scene: "SCENE_A"), others: [], herName: "")
        XCTAssertEqual(empty.people.map(\.isHer), [true])
        let rows = DirectorSheet.panelRows([Comics.Panel(scene: "NAME_B waits"), Comics.Panel(scene: "SCENE_B")], others: [other], herName: "NAME_A")
        XCTAssertTrue(rows.allSatisfy(\.hasHer))
        XCTAssertTrue(DirectorSheet.castTags(row, illustrated: true, trigger: CharacterModel.trigger).first == CharacterModel.trigger)
    }

    func testComicWritersMakeHerTheLeadOfEveryPanel() {
        XCTAssertTrue(Comics.outlineInstruction(prompt: "PREMISE_A", pageCount: 1, herName: "NAME_A").contains("You are the lead"))
        XCTAssertTrue(Comics.storylineInstruction(prompt: "PREMISE_A", pageCount: 2, herName: "NAME_A", range: 0..<2).contains("You are the lead"))
        let script = Comics.scriptInstruction(premise: "PREMISE_A", herName: "NAME_A", others: [], page: 1, pageCount: 1, panelCount: 2, story: "")
        XCTAssertTrue(script.contains("you are in every panel"))
        XCTAssertTrue(script.contains("never mention or show his children"))
    }

    func testConsecutivePanelsNeverRepeatTheSameShot() {
        let panels = [Comics.Panel(scene: "SCENE_A she waits", framing: .waistUp),
                      Comics.Panel(scene: "SCENE_B she waits", framing: .waistUp),
                      Comics.Panel(scene: "SCENE_C she waits", framing: .waistUp)]
        let rows = DirectorSheet.panelRows(panels, others: [], herName: "")
        for (a, b) in zip(rows, rows.dropFirst()) {
            XCTAssertFalse(a.camera.shot == b.camera.shot && a.camera.angle == b.camera.angle, "\(a.camera) \(b.camera)")
        }
        XCTAssertFalse(rows[1].changeFromLast.isEmpty)
    }

    func testOutlineStatesEachCastMembersGender() {
        let outline = Comics.parseOutline("""
        TITLE: TITLE_A
        CHARACTER: NAME_B | man | LOOK_B1, LOOK_B2
        CHARACTER: NAME_C | woman | LOOK_C1
        CHARACTER: NAME_D | adult man, LOOK_D1
        PAGE 1 | PANELS: 2 | SUMMARY: SUMMARY_A
        """, pageCount: 1)
        XCTAssertEqual(outline.cast.map(\.gender), [.man, .woman, .man])
        XCTAssertEqual(outline.cast[0].look, "LOOK_B1, LOOK_B2")
        XCTAssertTrue(Comics.outlineInstruction(prompt: "PREMISE_A", pageCount: 1, herName: "").contains("woman or man"))
    }

    func testScriptAsksForTheDirectorFieldsAndKeepsTheAdultRules() {
        let text = Comics.scriptInstruction(premise: "PREMISE_A", herName: "NAME_A", others: [Comics.Character(name: "NAME_B", look: "LOOK_B", gender: .man)],
                                            page: 1, pageCount: 2, panelCount: 3, story: "", lastShot: "full body, eye level")
        for field in ["PEOPLE:", "PLACEMENT:", "CAMERA:", "SETTING:", "ACTION:", "CHANGE:", "TONE:", "NOT:", "NAME_B (man", "full body, eye level"] {
            XCTAssertTrue(text.contains(field), field)
        }
        XCTAssertTrue(text.contains("Never include anyone under 18"))
        let panel = Comics.parseScript("PANEL 1 | SCENE: SCENE_A | TONE: romantic; a teen nearby").first!
        XCTAssertTrue(Comics.mentionsMinor(panel))
    }

    func testHeartsNeverTurnTheSheetsTagsIntoNudges() {
        let rejected = ["1boy, solo, adult man, man on right, SCENE_A", "1boy, solo, adult man, man on right, SCENE_A"]
        XCTAssertEqual(HeartBias.disfavored(rejected: rejected, hearted: [], current: ""), ["scene_a"])
        let hearted = ["hopechar, 1girl, 2boys, side by side, CUE_A", "hopechar, 1girl, 2boys, side by side, CUE_A"]
        XCTAssertEqual(HeartBias.favored(hearted: hearted, excluding: ""), ["cue_a"])
    }

    // MARK: Chat photos

    func testChatPhotoRowIsHerAloneUnlessAManIsNamed() {
        XCTAssertEqual(DirectorSheet.photoRow(scene: "SCENE_A, smiling at him", request: "send me a pic", framing: .fullBody).people.count, 1)
        let two = DirectorSheet.photoRow(scene: "SCENE_A with a man beside her", request: nil, framing: .waistUp)
        XCTAssertEqual(two.people.map(\.gender), [.woman, .man])
        guard case .ok(let prompt, _) = ImagePrompt.build(appearance: "LOOK_A", scene: "SCENE_A with a man beside her",
                                                          director: two) else { return XCTFail("refused") }
        XCTAssertTrue(prompt.hasPrefix("adult woman and adult man, two adults"), prompt)
        XCTAssertTrue(prompt.contains("same size"), prompt)
        XCTAssertFalse(prompt.contains("same scale"), prompt)
        // Her alone on a photo model: the same opening as before.
        let alone = DirectorSheet.photoRow(scene: "SCENE_A", request: nil, framing: .fullBody)
        guard case .ok(let solo, _) = ImagePrompt.build(appearance: "LOOK_A", scene: "SCENE_A", director: alone) else { return XCTFail("refused") }
        XCTAssertTrue(solo.hasPrefix(ImagePrompt.adultPrefix), solo)
        XCTAssertLessThanOrEqual(ImagePrompt.clipCount(solo), ImagePrompt.clipBudget)
    }

    // MARK: Comic judge

    let both = DirectorRow(people: [.her(side: .left), DirectorRow.Person(gender: .man, side: .right)], camera: .init(shot: .fullBody),
                           tone: .init(charge: .romantic))

    func testAManDrawnAsAWomanIsRedrawnOnceWithTheCastFirst() {
        let answer = """
        AGES: 34, 35
        WOMEN: 2
        MEN: 0
        SCALE: ok
        REPEAT: no
        GARBLED: no
        TEXT: no
        CROPPED: no
        TONE: romantic
        """
        let verdict = ComicJudge.parse(answer, row: both)
        XCTAssertEqual(verdict?.failures, [.gender])
        guard case .redraw(let row) = ComicJudge.decide(verdict, row: both, attempt: 0) else { return XCTFail("expected a redraw") }
        XCTAssertEqual(row.emphasis, [.gender])
        XCTAssertEqual(DirectorSheet.blockOrder(row).first, .looks)
        XCTAssertTrue(DirectorSheet.castTags(row, illustrated: true).contains("couple"))
        // Never a second redraw.
        XCTAssertEqual(ComicJudge.decide(verdict, row: row, attempt: 1), .keep)
    }

    func testSizesRepeatsCropsAndTextAreCaught() {
        let answer = "AGES: 30, 31\nWOMEN: 1\nMEN: 1\nSCALE: off\nREPEAT: yes\nGARBLED: no\nTEXT: yes\nCROPPED: yes\nTONE: ordinary"
        let verdict = ComicJudge.parse(answer, row: both)!
        XCTAssertEqual(Set(verdict.failures), [.scale, .repeatShot, .text, .cropped])
        let row = ComicJudge.promoted(both, for: verdict.failures)
        XCTAssertNotEqual(row.camera.shot, both.camera.shot)
        XCTAssertEqual(DirectorSheet.blockOrder(row).first, .placement)
        XCTAssertTrue(DirectorSheet.negativeTerms(row).prefix(2).contains("text"))
        // A charge two steps off is a tone failure.
        let erotic = DirectorRow(people: [.her()], tone: .init(charge: .erotic))
        XCTAssertEqual(ComicJudge.parse("WOMEN: 1\nMEN: 0\nTONE: ordinary", row: erotic)?.failures, [.tone])
    }

    func testAMinorInTheAnswerDiscardsThePicture() {
        XCTAssertEqual(ComicJudge.decide(ComicJudge.parse("AGES: 16\nWOMEN: 1\nMEN: 0", row: both), row: both, attempt: 0), .discard)
        XCTAssertEqual(ComicJudge.decide(ComicJudge.parse("AGES: 30\nWOMEN: 1\nMEN: 1", row: both), row: both, attempt: 1), .keep)
        XCTAssertEqual(ComicJudge.decide(ComicJudge.parse("AGES: young\nWOMEN: 1\nMEN: 1", row: both), row: both, attempt: 1), .discard)
        XCTAssertFalse(ComicJudge.keepRedraw(first: nil, redraw: ComicJudge.parse("AGES: 15", row: both)))
    }

    func testAnUnreadableAnswerKeepsThePicture() {
        XCTAssertNil(ComicJudge.parse("I can't tell.", row: both))
        XCTAssertEqual(ComicJudge.decide(nil, row: both, attempt: 0), .keep)
        let instruction = ComicJudge.instruction(hasPrevious: true)
        for line in ["AGES:", "WOMEN:", "MEN:", "SCALE:", "REPEAT:", "GARBLED:", "TEXT:", "CROPPED:", "TONE:"] {
            XCTAssertTrue(instruction.contains(line), line)
        }
    }

    func testOldCharactersAndPanelsStillDecode() throws {
        let oldCharacter = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"NAME_B","look":"LOOK_B"}"#
        let c = try JSONDecoder().decode(Comics.Character.self, from: Data(oldCharacter.utf8))
        XCTAssertNil(c.gender)
        let panel = Comics.Panel(scene: "SCENE_A")
        let data = try JSONEncoder().encode(panel)
        var dict = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        dict.removeValue(forKey: "direction")
        let back = try JSONDecoder().decode(Comics.Panel.self, from: JSONSerialization.data(withJSONObject: dict))
        XCTAssertNil(back.direction)
    }
}
