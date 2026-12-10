import XCTest
@testable import HopeCore

/// Hearted replies become training conversations: his turns before, her loved reply last.
final class LovedExportTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func turn(_ role: ChatRole, _ text: String, at minutes: Double, hearted: Bool = false) -> LovedExport.Turn {
        LovedExport.Turn(role: role, content: text, createdAt: t0.addingTimeInterval(minutes * 60), hearted: hearted)
    }

    func testOnlyHeartedRepliesOfHersBecomeConversations() {
        let chat = [
            turn(.user, "FACT_A", at: 0),
            turn(.assistant, "REPLY_A", at: 1),
            turn(.user, "FACT_B", at: 2, hearted: true),
            turn(.assistant, "REPLY_B", at: 3, hearted: true),
        ]
        let pairs = LovedExport.pairs(from: chat)
        XCTAssertEqual(pairs.count, 1)
        XCTAssertEqual(pairs[0].turns.map(\.content), ["FACT_A", "REPLY_A", "FACT_B", "REPLY_B"])
        XCTAssertEqual(pairs[0].turns.last?.role, .assistant)
        XCTAssertEqual(pairs[0].lovedID, chat[3].id)
    }

    func testContextStartsWithHimAndAlternates() {
        let chat = [
            turn(.assistant, "OPENER", at: 0),
            turn(.user, "LINE_1", at: 1),
            turn(.user, "LINE_2", at: 1.2),
            turn(.assistant, "REPLY", at: 2, hearted: true),
        ]
        let pair = LovedExport.pairs(from: chat)[0]
        XCTAssertEqual(pair.turns.map(\.role), [.user, .assistant])
        XCTAssertEqual(pair.turns[0].content, "LINE_1\nLINE_2")
    }

    func testHerBurstIsOneReplyAndCountedOnce() {
        let chat = [
            turn(.user, "ASK", at: 0),
            turn(.assistant, "PART_1", at: 1, hearted: true),
            turn(.assistant, "PART_2", at: 1.5, hearted: true),
        ]
        let pairs = LovedExport.pairs(from: chat)
        XCTAssertEqual(pairs.count, 1)
        XCTAssertEqual(pairs[0].turns.last?.content, "PART_1\nPART_2")
    }

    func testContextNeverCrossesALongSilence() {
        let chat = [
            turn(.user, "YESTERDAY", at: 0),
            turn(.assistant, "OLD_REPLY", at: 1),
            turn(.user, "TODAY", at: 60 * 10),
            turn(.assistant, "REPLY", at: 60 * 10 + 1, hearted: true),
        ]
        XCTAssertEqual(LovedExport.pairs(from: chat)[0].turns.map(\.content), ["TODAY", "REPLY"])
    }

    func testReplyWithNothingFromHimIsSkipped() {
        let chat = [turn(.assistant, "FIRST_MESSAGE", at: 0, hearted: true)]
        XCTAssertTrue(LovedExport.pairs(from: chat).isEmpty)
    }

    func testContextIsCapped() {
        var chat: [LovedExport.Turn] = []
        for i in 0..<40 { chat.append(turn(i.isMultiple(of: 2) ? .user : .assistant, "TURN_\(i)", at: Double(i))) }
        chat.append(turn(.assistant, "REPLY", at: 41, hearted: true))
        let pair = LovedExport.pairs(from: chat)[0]
        XCTAssertLessThanOrEqual(pair.turns.count, LovedExport.maxContextTurns + 1)
        XCTAssertEqual(pair.turns.first?.role, .user)
    }

    func testPhotoReplyIsMarked() {
        let chat = [turn(.user, "ASK", at: 0), turn(.assistant, "CAPTION\n[photo: SCENE_A]", at: 1, hearted: true)]
        XCTAssertTrue(LovedExport.pairs(from: chat)[0].hasPhoto)
    }

    func testJSONLines() throws {
        let chat = [turn(.user, "ASK \"quoted\"", at: 0), turn(.assistant, "REPLY", at: 1, hearted: true)]
        let file = LovedExport.jsonl(LovedExport.pairs(from: chat)) { _ in "SYSTEM_A" }
        XCTAssertTrue(file.hasSuffix("\n"))
        let line = try XCTUnwrap(file.split(separator: "\n").first)
        let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        let messages = try XCTUnwrap(object?["messages"] as? [[String: String]])
        XCTAssertEqual(messages.map { $0["role"] }, ["system", "user", "assistant"])
        XCTAssertEqual(messages[0]["content"], "SYSTEM_A")
        XCTAssertEqual(messages[1]["content"], "ASK \"quoted\"")
        XCTAssertEqual(LovedExport.jsonl([]) { _ in "" }, "")
    }
}
