import Foundation
import XCTest
import CueCore

final class ManualSeekTests: XCTestCase {
    let first = "先看铜镜背面的纹饰，再看边缘刻下的编号。"
    let second = "翻开蓝色画册，远方港湾停着白色帆船。"
    let faq = FAQEntry(question: "印章怎么领取？", answer: "请带上蓝色票根，在大厅右侧的木桌旁排队领取。")

    func make() -> CueEngine {
        CueEngine(document: ScriptDocument(title: "展览", mainText: first + "\n\n" + second, questions: [faq]))
    }

    func testMainRewindFencesOldTranscriptionAndReplaysFromTappedCharacter() throws {
        let reader = make(), segment = UUID()
        let opening = "先看铜镜背面的纹饰"
        reader.ingest(opening, segmentID: segment)
        let card = try XCTUnwrap(reader.mainCards(count: 3).first)
        let start = "先看".count
        XCTAssertTrue(reader.seek(cardID: card.id, offset: start))
        XCTAssertEqual(reader.progress, CueProgress(mainOffset: start))
        reader.ingest(opening, segmentID: segment)
        reader.ingest(String(opening.prefix(3)), segmentID: segment)
        reader.ingest(opening, segmentID: segment)
        XCTAssertEqual(reader.progress.mainOffset, start)
        let fresh = "铜镜背面的纹饰再看"
        reader.ingest(opening + fresh, segmentID: segment)
        XCTAssertEqual(reader.progress.mainOffset, start + fresh.count)
        XCTAssertEqual(reader.mainCards(count: 3).first?.text, first)
    }

    func testTappedUpcomingCardAcrossLoopUsesItsOwnIdentityNotAnotherCopy() {
        let reader = make()
        let upcoming = reader.mainCards(count: 5)[3] // second paragraph of cycle two
        XCTAssertEqual(upcoming.text, second)
        let start = "翻开蓝色画册".count
        XCTAssertTrue(reader.seek(cardID: upcoming.id, offset: start))
        XCTAssertEqual(reader.progress, CueProgress(mainIndex: 1, mainOffset: start, cycle: 2))
        XCTAssertEqual(reader.mainCards(count: 3).first?.id, upcoming.id)
        reader.ingest("远方港湾停着白色帆船", segmentID: UUID())
        XCTAssertEqual(reader.progress, CueProgress(cycle: 3))
    }

    func testParkedFAQCanBeSelectedAndFirstCardCanBeChosenAgain() throws {
        let reader = make(), segment = UUID()
        let opening = "先看铜镜背面"
        reader.ingest(opening, segmentID: segment)
        let saved = reader.progress
        reader.answer(faq.id)
        reader.returnToMain()
        let side = try XCTUnwrap(reader.displayedSecondaryCard)
        let start = "请带上蓝色票根在大厅".count
        XCTAssertTrue(reader.seek(cardID: side.id, offset: start))
        XCTAssertEqual(reader.secondaryOffset, start)
        XCTAssertEqual(reader.progress, saved)
        XCTAssertEqual(reader.activeAnswerID, faq.id)
        let fresh = "右侧的木桌旁排队"
        reader.ingest(opening + fresh, segmentID: segment)
        XCTAssertEqual(reader.secondaryOffset, start + fresh.count)
        XCTAssertEqual(reader.progress, saved)
        let main = reader.mainCards(count: 3)[0]
        XCTAssertTrue(reader.seek(cardID: main.id, offset: 0))
        XCTAssertNil(reader.secondaryCard)
        XCTAssertEqual(reader.displayedSecondaryCard, side)
        XCTAssertEqual(reader.displayedSecondaryOffset, start + fresh.count)
        XCTAssertEqual(reader.progress.mainOffset, 0)
    }

    func testInvalidAndStaleTargetsLeaveRouteAndCursorUntouched() throws {
        let reader = make()
        let card = reader.mainCards(count: 3)[0]
        reader.answer(faq.id)
        let side = try XCTUnwrap(reader.secondaryCard)
        for offset in [-1, CueText.normalized(first).count, Int.max] {
            XCTAssertFalse(reader.seek(cardID: card.id, offset: offset))
        }
        XCTAssertFalse(reader.seek(cardID: side.id, offset: -1))
        XCTAssertFalse(reader.seek(cardID: "missing", offset: 0))
        XCTAssertEqual(reader.activeAnswerID, faq.id)
        XCTAssertEqual(reader.progress, CueProgress())
        XCTAssertEqual(reader.secondaryOffset, 0)
        reader.returnToMain(); reader.next()
        XCTAssertFalse(reader.seek(cardID: card.id, offset: 0)) // stale prior main card, not a new loop
        let blank = CueEngine(document: ScriptDocument(title: "", mainText: "。"))
        XCTAssertFalse(blank.seek(cardID: blank.mainCards(count: 3)[0].id, offset: 0))
    }

    func testExplicitSideStartHonorsTappedOccurrenceBeforeAutomaticRoutingResumes() throws {
        let shared = "沿着青色围墙走到门口"
        let answer = FAQEntry(question: "如何去领取票根？", answer: "先把票夹收好。" + shared + "，然后找到收据。")
        let reader = CueEngine(document: ScriptDocument(title: "", mainText: shared + "，进入正厅再看蓝图。", questions: [answer]))
        reader.answer(answer.id)
        let id = try XCTUnwrap(reader.secondaryCard?.id)
        reader.returnToMain()
        XCTAssertTrue(reader.seek(cardID: id, offset: "先把票夹收好".count))
        let segment = UUID()
        reader.ingest("沿", segmentID: segment)
        XCTAssertEqual(reader.activeAnswerID, answer.id)
        reader.ingest(shared, segmentID: segment)
        XCTAssertEqual(reader.activeAnswerID, answer.id)
        XCTAssertEqual(reader.progress, CueProgress())
        XCTAssertEqual(reader.secondaryOffset, "先把票夹收好".count + shared.count)
        reader.ingest(shared + "进入正厅再看蓝图", segmentID: segment)
        XCTAssertNil(reader.secondaryCard)
    }
}
