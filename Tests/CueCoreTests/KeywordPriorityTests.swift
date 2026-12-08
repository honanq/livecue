import Foundation
import XCTest
@testable import CueCore

final class KeywordPriorityTests: XCTestCase {
    private let lead = "先把布样铺平"
    private let alias = "黑色线头"
    private let line = "翻到背面再看蓝色编号"
    private let faq = FAQEntry(question: "标本细节", keywords: ["示范记号、黑色线头"], answer: "  按照图签记录。  ")

    private func engine(_ main: String, _ questions: [FAQEntry]) -> CueEngine {
        CueEngine(document: ScriptDocument(title: "样稿", mainText: main, questions: questions))
    }

    func testEarlyTopicMatchStillRequiresMainReadingAfterItsAliasCompletes() {
        let reader = engine(lead + line + "收起样本", [faq]), id = UUID()
        reader.ingest(String(alias.dropLast()), segmentID: id)
        XCTAssertEqual(reader.activeAnswerID, faq.id)
        reader.ingest(alias, segmentID: id)
        let topic = alias + "聊聊蓝色编号"
        reader.ingest(topic, segmentID: id)
        XCTAssertEqual(reader.activeAnswerID, faq.id)
        XCTAssertEqual(reader.progress.mainOffset, 0)
        reader.ingest(topic + line, segmentID: id)
        XCTAssertNil(reader.secondaryCard)
        XCTAssertEqual(reader.progress.mainOffset, (lead + line).count)
    }

    func testOneRecognitionPacketShowsKeywordAnswerAndResumesAtConfirmedMainSuffix() {
        let reader = engine(lead + alias + line + "收起样本", [faq])
        reader.ingest(lead + alias + line, segmentID: UUID())
        XCTAssertEqual(reader.displayedSecondaryCard?.text, faq.answer)
        XCTAssertNil(reader.activeAnswerID)
        XCTAssertEqual(reader.progress.mainOffset, (lead + alias + line).count)
    }

    func testEverySplitOfMainSharedAliasOpensVerbatimAnswerAndResumesAtItsLine() {
        for split in 0...alias.count {
            let reader = engine(lead + alias + line + "收起样本", [faq]), id = UUID()
            reader.ingest(lead + alias.prefix(split), segmentID: id)
            let heard = lead + alias
            reader.ingest(heard, segmentID: id)
            XCTAssertEqual(reader.activeAnswerID, faq.id, "split \(split)")
            XCTAssertEqual(reader.displayedSecondaryCard?.text, faq.answer)
            XCTAssertEqual(reader.secondaryOffset, 0)
            XCTAssertEqual(reader.progress.mainOffset, heard.count)
            reader.ingest(heard + "！", segmentID: id)
            XCTAssertEqual(reader.activeAnswerID, faq.id)
            var speech = heard
            for ch in line { speech.append(ch); reader.ingest(speech, segmentID: id) }
            XCTAssertNil(reader.secondaryCard)
            XCTAssertEqual(reader.progress.mainOffset, (heard + line).count)
        }
    }

    func testAliasAnywhereEvenOutsideTopicWindowAndRealReadingFindsEarlierUniqueLine() {
        let reader = engine(lead + alias + line + "归还盒子", [faq]), id = UUID()
        let trailingNoise = String(repeating: "嗯", count: 80)
        let utterance = "有人说" + alias + trailingNoise
        reader.ingest(utterance, segmentID: id)
        XCTAssertEqual(reader.activeAnswerID, faq.id)
        let theme = utterance + "聊聊蓝色编号"
        reader.ingest(theme, segmentID: id)
        XCTAssertEqual(reader.activeAnswerID, faq.id)
        let echoed = theme + alias
        reader.ingest(echoed, segmentID: id)
        XCTAssertEqual(reader.activeAnswerID, faq.id)
        reader.ingest(echoed + line, segmentID: id)
        XCTAssertNil(reader.secondaryCard)
        XCTAssertEqual(reader.progress.mainOffset, (lead + alias + line).count)
        reader.ingest(echoed + line + alias, segmentID: id)
        XCTAssertEqual(reader.activeAnswerID, faq.id)
        reader.ingest(echoed + line + alias + lead, segmentID: id)
        XCTAssertNil(reader.secondaryCard)
        XCTAssertEqual(reader.progress.mainOffset, lead.count)
    }

    func testSameAliasReadsItsAnswerWhileDifferentAliasReplacesItImmediately() {
        let first = FAQEntry(question: "颜色", keywords: [alias], answer: "展开纸卷" + alias + "按页登记")
        let next = FAQEntry(question: "编号", keywords: ["银色图签"], answer: "请看目录。")
        let reader = engine(lead + alias + line, [first, next]), id = UUID()
        reader.ingest(alias, segmentID: id)
        XCTAssertEqual(reader.activeAnswerID, first.id)
        let body = "展开纸卷" + alias
        for n in 1...body.count { reader.ingest(alias + body.prefix(n), segmentID: id) }
        XCTAssertEqual(reader.activeAnswerID, first.id)
        XCTAssertEqual(reader.secondaryOffset, body.count)
        reader.ingest(alias + body + "银色图签", segmentID: id)
        XCTAssertEqual(reader.activeAnswerID, next.id)
        XCTAssertEqual(reader.secondaryOffset, 0)
    }

    func testKeywordFromPartialParagraphAndManualSeekFence() throws {
        let side = "河口停着一只红船"
        let reader = engine(lead + alias + line + "收起样本\n\n" + side + "岸边挂着风铃", [faq]), id = UUID()
        reader.ingest(side, segmentID: id)
        XCTAssertEqual(reader.secondaryCard?.isAnswer, false)
        reader.ingest(side + alias, segmentID: id)
        XCTAssertEqual(reader.activeAnswerID, faq.id)
        let main = try XCTUnwrap(reader.mainCards(count: 3).first)
        XCTAssertTrue(reader.seek(cardID: main.id, offset: 0))
        reader.ingest(side, segmentID: id)
        reader.ingest(side + alias + "啊", segmentID: id)
        XCTAssertNil(reader.secondaryCard)
        let prefix = side + alias + "啊" + "黑色"
        reader.ingest(prefix, segmentID: id)
        XCTAssertTrue(reader.seek(cardID: main.id, offset: 0))
        reader.ingest(prefix + "线头", segmentID: id)
        XCTAssertNil(reader.activeAnswerID)
        reader.ingest(prefix + "线头" + lead + alias, segmentID: id)
        XCTAssertEqual(reader.activeAnswerID, faq.id)
        let newID = UUID()
        reader.ingest(line, segmentID: newID)
        XCTAssertNil(reader.activeAnswerID)
        reader.ingest(prefix + alias, segmentID: id)
        XCTAssertNil(reader.activeAnswerID)
    }

    func testRevisionAtLiveTailCanCompleteAnAliasAndOldCorrectedPrefixCannot() {
        let reader = engine(lead + alias + line, [faq]), id = UUID()
        reader.ingest(lead + "黑色线图", segmentID: id)
        reader.ingest(lead + alias, segmentID: id)
        XCTAssertEqual(reader.activeAnswerID, faq.id)
        reader.returnToMain()
        reader.ingest(lead + alias + line, segmentID: id)
        reader.ingest(lead + "黑色线图" + line, segmentID: id)
        reader.ingest(lead + alias + line + "呀", segmentID: id)
        XCTAssertNil(reader.activeAnswerID)
    }

    func testOnlyLiteralConfiguredAliasesAndNarrowParticleVariantsHavePriority() {
        let short = FAQEntry(question: "普通题目", keywords: ["洗", "多少钱", "ＣＡＦÉ２"], answer: "普通回答")
        let longWord = String(repeating: "蓝色纸片", count: 18) + "甲"
        let long = FAQEntry(question: "长句", keywords: [longWord], answer: "完整原文")
        let variant = FAQEntry(question: "细节乙", keywords: ["褐色的吊牌"], answer: "另一条原文")
        let index = SideCueIndex(document: ScriptDocument(title: "", mainText: "", questions: [faq, short, long, variant]), paragraphs: [])
        func hit(_ speech: String) -> UUID? {
            let text = Array(CueText.normalized(speech))
            return index.keywordHits(in: text, changed: 0..<text.count, after: 0, floor: 0).last?.id
        }
        for word in ["洗", "多少钱", "cafe2"] { XCTAssertEqual(hit(word), short.id, word) }
        XCTAssertEqual(hit(longWord), long.id)
        XCTAssertEqual(hit("黑色的线头"), faq.id)
        XCTAssertEqual(hit("褐色吊牌"), variant.id)
        for word in ["色线", "黑线头", "线头", "普通题目", "普通回答", "黑涩线头", "黑色的的线头", "普通"] {
            XCTAssertNil(hit(word), word)
        }
    }

    func testSharedAliasDeclinesAndLongerOrExactAliasResolvesIndependentOfOrder() {
        let first = FAQEntry(question: "样本甲", keywords: [alias, "银色标记"], answer: "原文甲")
        let second = FAQEntry(question: "样本乙", keywords: [alias, "左边" + alias, "银色的标记"], answer: "原文乙")
        for entries in [[first, second], [second, first]] {
            for (speech, expected) in [(alias, nil as UUID?), ("左边" + alias, second.id),
                                        ("银色的标记", second.id), ("银色标记", first.id)] {
                let reader = engine(speech + "写在样本上", entries)
                reader.ingest(speech, segmentID: UUID())
                XCTAssertEqual(reader.activeAnswerID, expected, speech)
            }
        }
    }
}
