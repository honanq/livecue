import Foundation
import XCTest
import CueCore

final class MainPriorityTests: XCTestCase {
    private let shipping = FAQEntry(question: "运费如何计算", keywords: ["包邮"], answer: "结算页会列出费用。")
    private let shippingCard = "先翻开桌上的商品目录，最后一页列着包邮地区。"

    private func engine(_ paragraphs: [String], questions: [FAQEntry] = [], mainIndex: Int = 0) -> CueEngine {
        let document = ScriptDocument(title: "试播", mainText: paragraphs.joined(separator: "\n\n"), questions: questions)
        return CueEngine(document: document, progress: CueProgress(mainIndex: mainIndex))
    }

    func testGrowingSharedPrefixReturnsFromActiveParagraphToMain() {
        let shared = "青色釉面映着灯光"
        let sideLead = "东厅展出陶瓷花瓶"
        let side = sideLead + shared + "旁边标有编号"
        let reader = engine([shared + "沿着边缘能看见细纹", side])
        let id = UUID()
        var transcript = sideLead
        reader.ingest(transcript, segmentID: id)
        XCTAssertEqual(reader.secondaryCard?.text, side)
        XCTAssertEqual(reader.secondaryOffset, sideLead.count)

        for (index, character) in shared.enumerated() {
            transcript.append(character)
            reader.ingest(transcript, segmentID: id)
            if index + 1 >= 4 { XCTAssertNil(reader.secondaryCard, transcript) }
        }
        XCTAssertEqual(reader.progress, CueProgress(mainOffset: shared.count))
    }

    func testTolerantMainContinuationWinsOverExactActiveAnswer() {
        let opening = "先把地图展开"
        let continuation = "沿着东侧长廊走到展厅"
        let recognized = "沿着西侧长廊走到展厅"
        let faq = FAQEntry(question: "徽章在哪里领取", answer: recognized + "再找志愿者领取")
        let reader = engine([opening + continuation + "就能看到沙盘"], questions: [faq])
        let id = UUID()
        reader.ingest(opening, segmentID: id)
        let transcript = opening + faq.question
        reader.ingest(transcript, segmentID: id)
        XCTAssertEqual(reader.activeAnswerID, faq.id)
        XCTAssertEqual(reader.progress, CueProgress(mainOffset: opening.count))

        reader.ingest(transcript + recognized, segmentID: id)
        XCTAssertNil(reader.secondaryCard)
        XCTAssertEqual(reader.progress, CueProgress(mainOffset: opening.count + continuation.count))
    }

    func testOnlyCurrentParagraphCanClaimSharedFAQKeyword() {
        let lines = ["沿着蓝色箭头就能到达出口。", shippingCard]
        for speech in ["这款包邮吗", "有人问这款包邮吗"] {
            let onTopic = engine(lines, questions: [shipping], mainIndex: 1)
            onTopic.ingest(speech, segmentID: UUID())
            XCTAssertNil(onTopic.secondaryCard, speech)
            XCTAssertEqual(onTopic.cards(count: 3).first?.text, shippingCard, speech)

            let offTopic = engine(lines, questions: [shipping])
            offTopic.ingest(speech, segmentID: UUID())
            XCTAssertEqual(offTopic.activeAnswerID, shipping.id, speech)
        }
    }

    func testSharedTopicKeepsMainAndReturnsFromActiveParagraph() {
        let main = "木盒摆在展柜中央，锁扣饰有花纹。"
        let sideLead = "皮箱来自北方小镇"
        let side = sideLead + "，锁扣已经磨损。"
        let reader = engine([main, side])
        let topic = "聊聊锁扣"
        reader.ingest(topic, segmentID: UUID())
        XCTAssertNil(reader.secondaryCard)

        reader.ingest(sideLead, segmentID: UUID())
        XCTAssertEqual(reader.secondaryCard?.text, side)
        reader.ingest(topic, segmentID: UUID())
        XCTAssertNil(reader.secondaryCard)
        XCTAssertEqual(reader.cards(count: 3).first?.text, main)
    }

    func testFreshSideOnlyQuestionAfterSharedKeywordInCumulativeTranscript() {
        let pickup = FAQEntry(question: "徽章在哪里领取", answer: "请到东门的服务台。")
        let reader = engine([shippingCard], questions: [shipping, pickup])
        let id = UUID()
        let shared = "这款包邮吗"
        reader.ingest(shared, segmentID: id)
        XCTAssertNil(reader.secondaryCard)

        reader.ingest(shared + pickup.question, segmentID: id)
        XCTAssertEqual(reader.activeAnswerID, pickup.id)
        XCTAssertEqual(reader.secondaryCard?.text, pickup.answer)
    }
}
