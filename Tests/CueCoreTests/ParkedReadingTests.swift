import Foundation
import XCTest
import CueCore

final class ParkedReadingTests: XCTestCase {
    private let early = "𠮷野桥下停着木船"
    private let far = "晨雾散尽方见银色灯塔"
    private let lead = "打开地图，"
    private let filler = String(repeating: "高山流水", count: 40)
    private let answerLead = "珊瑚标本存放在东厅"
    private let answerMiddle = "玻璃柜门需要两把铜钥匙"
    private let faq = FAQEntry(question: "珊瑚标本怎么取出", keywords: ["珊瑚标本"],
                               answer: "珊瑚标本存放在东厅。玻璃柜门需要两把铜钥匙，管理员随后签字。")
    private var main: String { lead + early + "。锁扣完好。" + filler + far + "，海鸥仍在盘旋。" }

    private func engine(offset: Int = 0, side: String = "北极狐正在雪原觅食。") -> CueEngine {
        let doc = ScriptDocument(title: "展览", mainText: main + "\n\n" + side, questions: [faq])
        return CueEngine(document: doc, progress: CueProgress(mainOffset: offset))
    }

    func testRepeatedSentenceBoundaryDoesNotSwallowTheNextQuestion() {
        let first = String(repeating: "走进展厅可以看到左侧的橱窗。", count: 8)
        let anchor = "青铜镜背刻着一只展翅的白鹤。"
        let bridge = String(repeating: "继续往前走就能看到展厅的出口。", count: 8)
        let before = CueText.normalized(first + anchor + bridge)
        let main = first + anchor + bridge + "出口处摆着下一场展览的宣传册。"
        let question = FAQEntry(question: "纪念邮戳在哪里盖？", keywords: ["邮戳"], answer: "领取时先出示票根，再把明信片放到工作人员面前。")
        let reader = CueEngine(document: ScriptDocument(title: "展览", mainText: main + "\n\n夜空中的星星各有自己的运行轨道。", questions: [question]))
        let id = UUID()
        for end in stride(from: 32, to: before.count, by: 32) {
            reader.ingest(String(before.prefix(end)), segmentID: id)
            XCTAssertEqual(reader.progress.mainOffset, end)
        }
        reader.ingest(before, segmentID: id)
        XCTAssertEqual(reader.progress.mainOffset, before.count)
        reader.ingest(before + question.question, segmentID: id)
        XCTAssertEqual(reader.activeAnswerID, question.id, "progress=\(reader.progress) notice=\(String(describing: reader.notice))")
        XCTAssertEqual(reader.displayedSecondaryCard?.text, question.answer)
        reader.ingest(before + question.question + anchor, segmentID: id)
        XCTAssertNil(reader.secondaryCard)
        XCTAssertEqual(reader.progress.mainOffset, CueText.normalized(first + anchor).count)
        XCTAssertEqual(reader.displayedSecondaryCard?.text, question.answer)
    }

    func testTopicReturnWaitsForGrowingUniquePhraseThenMovesBeforeSavedOffset() {
        let saved = 90
        let reader = engine(offset: saved)
        reader.answer(faq.id)
        reader.ingest(answerLead, segmentID: UUID())
        let id = UUID()
        var speech = "聊聊锁扣"
        reader.ingest(speech, segmentID: id)
        XCTAssertNil(reader.secondaryCard)
        XCTAssertEqual(reader.progress.mainOffset, saved)
        for character in early {
            speech.append(character)
            reader.ingest(speech, segmentID: id)
        }
        XCTAssertEqual(reader.progress.mainOffset, CueText.normalized(lead + early).count)
        XCTAssertEqual(reader.displayedSecondaryCard?.text, faq.answer)
        XCTAssertEqual(reader.displayedSecondaryOffset, answerLead.count)
        XCTAssertNil(reader.activeAnswerID)
        XCTAssertEqual(reader.cards(count: 4), reader.mainCards(count: 4))
    }

    func testMixedAnswerAndFarMainSentenceCommitBothCursors() {
        let reader = engine(offset: 2)
        reader.answer(faq.id)
        let id = UUID()
        reader.ingest(answerLead, segmentID: id)
        let moreAnswer = "玻璃柜门"
        let mixed = answerLead + moreAnswer + far
        reader.ingest(mixed, segmentID: id)
        XCTAssertNil(reader.secondaryCard)
        XCTAssertEqual(reader.progress.mainOffset, CueText.normalized(lead + early + "锁扣完好" + filler + far).count)
        XCTAssertEqual(reader.displayedSecondaryOffset, (answerLead + moreAnswer).count)
        let saved = reader.progress
        reader.ingest(answerLead, segmentID: id)
        reader.ingest(mixed + "嗯", segmentID: id)
        XCTAssertEqual(reader.progress, saved)
        XCTAssertNil(reader.secondaryCard)
    }

    func testManualNavigationRetainsCursorAndNewDocumentStartsEmpty() {
        let reader = engine(offset: 72)
        reader.answer(faq.id)
        let id = UUID()
        reader.ingest(answerLead, segmentID: id)
        let card = reader.secondaryCard
        reader.next()
        XCTAssertEqual(reader.progress.mainOffset, 72)
        XCTAssertNil(reader.secondaryCard)
        XCTAssertEqual(reader.secondaryOffset, 0)
        XCTAssertEqual(reader.activeOffset, 72)
        reader.ingest(answerLead + faq.question, segmentID: id)
        XCTAssertEqual(reader.activeAnswerID, faq.id)
        XCTAssertEqual(reader.secondaryOffset, answerLead.count)
        reader.returnToMain()
        reader.next()
        reader.previous()
        reader.restart()
        reader.ingest(answerLead + faq.question + "嗯", segmentID: id)
        XCTAssertEqual(reader.progress, CueProgress())
        XCTAssertNil(reader.activeAnswerID)
        XCTAssertEqual(reader.displayedSecondaryCard, card)
        XCTAssertEqual(reader.displayedSecondaryOffset, answerLead.count)
        let reloaded = CueEngine(document: ScriptDocument(title: "另一份稿件", mainText: main), progress: reader.progress)
        XCTAssertNil(reloaded.displayedSecondaryCard)
        XCTAssertEqual(reloaded.displayedSecondaryOffset, 0)
    }

    func testParkedAnswerBodyResumesWithoutQuestionAndNewParagraphReplacesIt() {
        let other = "翡翠展品来自南方" + String(repeating: "红砖石墙", count: 36)
        let newPhrase = "屋檐雕刻着凤凰羽毛"
        let side = other + newPhrase + "，末尾有题款。"
        let reader = engine(side: side)
        reader.ingest(answerMiddle, segmentID: UUID())
        XCTAssertNil(reader.displayedSecondaryCard)
        reader.answer(faq.id)
        reader.ingest(answerLead, segmentID: UUID())
        reader.ingest(early, segmentID: UUID())
        XCTAssertNil(reader.secondaryCard)
        let saved = reader.progress
        reader.ingest("钥匙", segmentID: UUID())
        XCTAssertNil(reader.secondaryCard)
        reader.ingest(answerMiddle, segmentID: UUID())
        XCTAssertEqual(reader.activeAnswerID, faq.id)
        XCTAssertEqual(reader.secondaryOffset, (answerLead + answerMiddle).count)
        XCTAssertEqual(reader.progress, saved)
        reader.returnToMain()
        reader.ingest(newPhrase, segmentID: UUID())
        XCTAssertEqual(reader.secondaryCard?.text, side)
        XCTAssertEqual(reader.displayedSecondaryCard, reader.secondaryCard)
        XCTAssertEqual(reader.displayedSecondaryOffset, (other + newPhrase).count)
    }

    func testFreshParagraphAfterUnansweredQuestionInCumulativeTranscript() {
        for ending in ["吗", "？"] {
            let reader = engine()
            let id = UUID()
            let unknown = "请问附近可以租雨伞" + ending
            reader.ingest(unknown, segmentID: id)
            XCTAssertNil(reader.secondaryCard)
            XCTAssertNotNil(reader.notice)
            reader.ingest(unknown + "北极狐正在雪原", segmentID: id)
            XCTAssertEqual(reader.secondaryCard?.text, "北极狐正在雪原觅食。")
            XCTAssertEqual(reader.secondaryOffset, "北极狐正在雪原".count)
            XCTAssertNil(reader.notice)
        }
    }

    func testQuestionAndAnswerInOneCallbackCompletionAndDeliberateRepeat() {
        for boundary in ["", "？"] {
            let reader = engine()
            let id = UUID()
            let question = faq.question + boundary
            reader.ingest(question + answerLead, segmentID: id)
            XCTAssertEqual(reader.activeAnswerID, faq.id)
            XCTAssertEqual(reader.displayedSecondaryOffset, answerLead.count)
            let complete = question + faq.answer
            reader.ingest(complete, segmentID: id)
            let end = CueText.normalized(faq.answer).count
            XCTAssertNil(reader.secondaryCard)
            XCTAssertEqual(reader.displayedSecondaryOffset, end)
            reader.ingest(complete + "。", segmentID: id)
            reader.ingest(complete + "嗯", segmentID: id)
            XCTAssertNil(reader.secondaryCard)
            XCTAssertEqual(reader.displayedSecondaryOffset, end)
            reader.ingest(complete + "嗯" + faq.question, segmentID: id)
            XCTAssertEqual(reader.activeAnswerID, faq.id)
            XCTAssertEqual(reader.displayedSecondaryOffset, 0)
        }
    }
}
