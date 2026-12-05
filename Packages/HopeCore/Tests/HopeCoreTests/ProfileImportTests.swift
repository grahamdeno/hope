import XCTest
@testable import HopeCore

/// A profile import overwrites only her details named in the file. Placeholder text only.
final class ProfileImportTests: XCTestCase {
    private var current: HerDetails {
        HerDetails(
            profile: PersonaProfile(herName: "NAME_OLD", personality: "TRAIT_OLD", inJokes: "JOKE_OLD", relationship: ""),
            coreSheet: "SHEET_OLD",
            voiceExamplesText: "LINE_OLD",
            neverMentionNames: "NAME_X"
        )
    }

    func testFileDetailsOverwriteAndBlanksStay() {
        let file = ProfileFile(
            persona: ["herName": "NAME_A", "relationship": "WORD_A", "inJokes": "  ", "unknownKey": "IGNORED"],
            coreSheet: "SHEET_A"
        )
        let plan = ProfileImport.plan(file, onto: current)
        XCTAssertEqual(plan.result.profile.herName, "NAME_A")
        XCTAssertEqual(plan.result.profile.relationship, "WORD_A")
        XCTAssertEqual(plan.result.profile.personality, "TRAIT_OLD", "not in the file: unchanged")
        XCTAssertEqual(plan.result.profile.inJokes, "JOKE_OLD", "blank in the file: unchanged")
        XCTAssertEqual(plan.result.coreSheet, "SHEET_A")
        XCTAssertEqual(plan.result.voiceExamplesText, "LINE_OLD")
        XCTAssertEqual(plan.result.neverMentionNames, "NAME_X")
        XCTAssertEqual(plan.lines.map(\.id), ["herName", "relationship", "coreSheet"])
        XCTAssertEqual(plan.lines.map(\.change), [.replaced, .filled, .replaced])
    }

    func testNeverMentionOnlyAdds() {
        let file = ProfileFile(neverMention: ["name_x", "NAME_Y"])
        let plan = ProfileImport.plan(file, onto: current)
        XCTAssertEqual(plan.result.neverMentionNames, "NAME_X, NAME_Y")
        let again = ProfileImport.plan(file, onto: plan.result)
        XCTAssertEqual(again.lines.map(\.change), [.same])
        XCTAssertFalse(again.changesAnything)
    }

    func testRoundTripAndRejects() throws {
        let file = current.profileFile(photoModel: .init(kind: "character", release: CharacterModel.tag))
        let read = try ProfileFile.read(file.encoded())
        XCTAssertEqual(read, file)
        XCTAssertEqual(ProfileImport.plan(read, onto: HerDetails()).result, current)
        XCTAssertThrowsError(try ProfileFile.read(Data("{\"a\":1}".utf8)))
        var newer = file
        newer.version = ProfileFile.currentVersion + 1
        XCTAssertThrowsError(try ProfileFile.read(newer.encoded()))
    }

    func testPhotoModelOnlyWhenThisBuildHasThatRelease() {
        XCTAssertEqual(ProfileImport.photoModelKind(.init(kind: "character", release: CharacterModel.tag)), .character)
        XCTAssertNil(ProfileImport.photoModelKind(.init(kind: "character", release: "OTHER_RELEASE")))
        XCTAssertNil(ProfileImport.photoModelKind(.init(kind: "KIND_NONE")))
        XCTAssertNil(ProfileImport.photoModelKind(nil))
    }
}
