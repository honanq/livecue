import Foundation
import XCTest
import CueCore

final class SideReplacementTests: XCTestCase {
    private let opening = "这里先看木质船模"
    private let continuation = "碧蓝色的海面泛起细细的浪花"
    private let oldStart = "彗星邮戳由观测站盖印"
    private let passageLead = String(repeating: "琥珀之中藏着远古的松针。", count: 12)
    private let anchor = "古松树皮上的纹理依然清晰"
    private let more = "树脂包裹了细长的叶柄"
    private let old = FAQEntry(question: "邮戳在哪里领取", keywords: ["邮戳"], answer: "彗星邮戳由观测站盖印，然后用松脂封蜡妥善保存。")
    private let wax = FAQEntry(question: "松脂封蜡怎么保存", keywords: ["松脂封蜡"], answer: "收进干燥的橡木盒，蓝色棉布用来隔开蜡块，随后轻轻合上盖子。")
    private var passage: String { passageLead + anchor + more + "末尾有一只小甲虫。" }

    private func engine() -> CueEngine {
        let doc = ScriptDocument(title: "讲解", mainText: [opening + continuation + "我们继续前进", passage].joined(separator: "\n\n"), questions: [old, wax])
        return CueEngine(document: doc)
    }

    func testMixedPartialReplacesUnfinishedFAQAtMiddleOfAnotherParagraphAndKeepsFollowing() {
        let reader = engine(), id = UUID()
        var speech = opening + old.question + "？"
        reader.ingest(speech, segmentID: id)
        let main = reader.progress
        speech += oldStart
        reader.ingest(speech, segmentID: id)
        XCTAssertEqual(reader.activeAnswerID, old.id)
        XCTAssertGreaterThan(reader.secondaryOffset, 0)
        speech += "然后" + anchor
        reader.ingest(speech, segmentID: id)
        let start = CueText.normalized(passageLead + anchor).count
        XCTAssertEqual(reader.secondaryCard?.text, passage)
        XCTAssertEqual(reader.secondaryOffset, start)
        XCTAssertEqual(reader.progress, main)
        let firstPassagePacket = speech
        for c in more {
            speech.append(c)
            reader.ingest(speech, segmentID: id)
            XCTAssertEqual(reader.secondaryCard?.text, passage)
        }
        XCTAssertEqual(reader.secondaryOffset, start + more.count)
        reader.ingest(firstPassagePacket, segmentID: id)
        reader.ingest(speech, segmentID: id)
        XCTAssertEqual(reader.secondaryOffset, start + more.count)
        XCTAssertEqual(reader.progress, main)
        reader.ingest(speech + continuation, segmentID: id)
        XCTAssertNil(reader.secondaryCard)
        XCTAssertEqual(reader.displayedSecondaryCard?.text, passage)
        XCTAssertEqual(reader.progress.mainOffset, (opening + continuation).count)
    }

    func testGrowingNewQuestionAndAnswerCanReplaceAnUnfinishedSideParagraph() {
        let reader = engine(), id = UUID()
        reader.ingest(anchor, segmentID: id)
        XCTAssertEqual(reader.secondaryCard?.text, passage)
        var speech = anchor
        for c in wax.question + "？" + "收进干燥的橡木盒" {
            speech.append(c)
            reader.ingest(speech, segmentID: id)
        }
        XCTAssertEqual(reader.activeAnswerID, wax.id)
        XCTAssertEqual(reader.secondaryOffset, "收进干燥的橡木盒".count)
        XCTAssertEqual(reader.progress, CueProgress())
    }

    func testUnfinishedAnswerCanBeReplacedByNewQuestionOrDirectlySpokenAnswerBody() {
        for askQuestion in [true, false] {
            let reader = engine(), id = UUID()
            reader.answer(old.id)
            reader.ingest(oldStart, segmentID: id)
            let line = "蓝色棉布用来隔开蜡块"
            let query = askQuestion ? wax.question + "？" : ""
            reader.ingest(oldStart + query + line, segmentID: id)
            XCTAssertEqual(reader.activeAnswerID, wax.id)
            XCTAssertEqual(reader.secondaryOffset, CueText.normalized("收进干燥的橡木盒，" + line).count)
            XCTAssertEqual(reader.progress, CueProgress())
        }
    }

    func testAmbiguousUtterancesAndOldSegmentDoNotReplaceOrResetActiveSide() {
        let reader = engine(), oldID = UUID(), newID = UUID()
        reader.answer(old.id)
        reader.ingest(oldStart, segmentID: oldID)
        reader.ingest("有几位正在提问", segmentID: newID)
        reader.ingest(oldStart + anchor, segmentID: oldID)
        XCTAssertEqual(reader.activeAnswerID, old.id)
        XCTAssertEqual(reader.secondaryOffset, oldStart.count)
        reader.ingest("有几位正在提问" + "然后用松脂封蜡", segmentID: newID)
        XCTAssertEqual(reader.activeAnswerID, old.id, "Reading an alias embedded in the current answer must keep that answer")
        XCTAssertEqual(reader.progress, CueProgress())
    }
}
