import Foundation
import XCTest
@testable import CueCore

final class SideCueIndexTests: XCTestCase {
    private func make(_ paragraphs: [String] = [], _ questions: [FAQEntry] = []) -> SideCueIndex {
        let document = ScriptDocument(title: "试播", mainText: paragraphs.joined(separator: "\n\n"),
                                      questions: questions)
        return SideCueIndex(document: document, paragraphs: paragraphs)
    }

    func testDistinctiveAliasOutsideQuestionWithNoSpokenCue() {
        let fee = FAQEntry(question: "运费怎么计算？", keywords: ["免运费、包邮；送上门"], answer: "订单页有运费明细。")
        let timing = FAQEntry(question: "下单多久可以发货？", answer: "发货时间见订单页。")
        let index = make(["欢迎来看今天的新品。"], [fee, timing])
        XCTAssertEqual(index.match("这个包邮吗？", excludingMain: 0), .faq(fee.id))
        XCTAssertEqual(index.match("免运费", excludingMain: 0), .faq(fee.id))
        XCTAssertEqual(index.match("我就想了解包邮这件事", excludingMain: 0), .faq(fee.id))
    }

    func testUnlabelledQuestionWithReorderedTopicsChoosesTheRightVariant() {
        let insole = FAQEntry(question: "鞋垫清洗以后怎么晾干？", answer: "请查看鞋垫标签。")
        let laces = FAQEntry(question: "鞋带清洗以后怎么晾干？", answer: "请查看鞋带标签。")
        let index = make([], [insole, laces])
        XCTAssertEqual(index.match("晾干之前，鞋带要先清洗吗？", excludingMain: -1), .faq(laces.id))
        XCTAssertNil(index.match("清洗以后怎么晾干？", excludingMain: -1))
    }

    func testShortUnlabelledTopicNeedsContextAndSharedTopicsAbstain() {
        let material = FAQEntry(question: "材质是什么？", answer: "详见成分表。")
        let index = make([], [material])
        XCTAssertEqual(index.match("这个是什么材质呢？", excludingMain: 0), .faq(material.id))
        XCTAssertNil(index.match("这个是什么？", excludingMain: 0))
    }

    func testSharedAliasAbstainsUntilSpeechDistinguishesTheQuestion() {
        let region = FAQEntry(question: "配送范围有哪些？", keywords: ["送货"], answer: "见配送范围。")
        let time = FAQEntry(question: "配送时间是多久？", keywords: ["送货"], answer: "见配送时间。")
        for entries in [[region, time], [time, region]] {
            let index = make([], entries)
            XCTAssertNil(index.match("这个送货吗？", excludingMain: 0))
            XCTAssertNil(index.match("配送怎么样？", excludingMain: 0))
            XCTAssertEqual(index.match("我想知道送货的范围", excludingMain: 0), .faq(region.id))
        }
    }

    func testAliasSharedWithAnotherUnlabelledQuestionNeedsMoreEvidence() {
        let afterSales = FAQEntry(question: "退货运费归谁承担？", keywords: ["运费"], answer: "见退货说明。")
        let dispatch = FAQEntry(question: "发货运费怎么计算？", answer: "见发货说明。")
        let index = make([], [afterSales, dispatch])
        XCTAssertNil(index.match("运费", excludingMain: 0))
        XCTAssertEqual(index.match("我问的是发货的运费", excludingMain: 0), .faq(dispatch.id))
    }

    func testDistantParagraphReturnsIndexForUnmodifiedSource() {
        let raw = "  替换滤芯（第３步）：取出旧滤芯，换上新滤芯。\n请保留包装。  "
        let paragraphs = ["今天聊聊这款水壶。", "先说尺寸和重量。", "然后看看杯子的颜色。", raw]
        let index = make(paragraphs)
        let speech = "滤芯用旧了，要怎么替换？"
        XCTAssertEqual(index.match(speech, excludingMain: 0), .paragraph(3))
        XCTAssertNil(index.match(speech, excludingMain: 3))
        XCTAssertNil(index.match(speech, excludingMain: 0, faqOnly: true))
        guard case let .paragraph(i)? = index.match("第3步取出旧滤芯", excludingMain: 0) else {
            return XCTFail("应定位含全角数字的原文段落")
        }
        XCTAssertEqual(paragraphs[i], raw)
    }

    func testIdenticalParagraphAnchorsAndFAQOnlyScope() {
        let faq = FAQEntry(question: "密封胶圈怎么清洗？", answer: "参看清洗说明。")
        let index = make(["开场。", "密封胶圈，清洗以后晾干。", "密封胶圈，清洗以后装回。"], [faq])
        XCTAssertNil(index.match("密封胶圈", excludingMain: 0))
        XCTAssertEqual(index.match("密封胶圈", excludingMain: 0, faqOnly: true), .faq(faq.id))
        XCTAssertEqual(index.match("清洗以后装回", excludingMain: 0), .paragraph(2))
    }

    func testWeakFillerAndAnswerOnlyTextAbstain() {
        let faq = FAQEntry(question: "请问这个商品是什么材质？", keywords: ["这个"], answer: "特定批次的标签为樱花粉。")
        let index = make(["请问这个商品可以怎么搭配？"], [faq])
        for speech in ["", "？！", "材", "怎么怎么怎么", "请问这个可以吗", "嗯嗯嗯嗯嗯", "樱花粉的标签"] {
            XCTAssertNil(index.match(speech, excludingMain: -1), speech)
        }
    }

    func testShortTopicAnnouncementsNeedDistinctiveParagraph() {
        let lines = ["欢迎来看今天的新品。", "这款杯子的材质是玻璃。", "按下锁扣即可打开杯盖。"]
        let index = make(lines)
        XCTAssertEqual(index.match("说一下材质", excludingMain: 0), .paragraph(1))
        XCTAssertEqual(index.match("聊聊锁扣", excludingMain: 0), .paragraph(2))
        XCTAssertNil(index.match("材质", excludingMain: 0))
        XCTAssertNil(make(lines + ["锁扣清洁后需要晾干。"]).match("聊聊锁扣", excludingMain: 0))
    }

    func testInterrogativeAliasPrefersFAQButEquallyRelevantFAQsAbstain() {
        let fee = FAQEntry(question: "运费怎么计算？", keywords: ["包邮", "免费配送"], answer: "以结算页为准。")
        let lines = ["开场白。", "这个包邮政策请看结算页，免费配送地区以页面为准。"]
        let index = make(lines, [fee])
        XCTAssertEqual(index.match("这个包邮吗？", excludingMain: 0), .faq(fee.id))
        XCTAssertEqual(index.match("这款可以免费配送吗", excludingMain: 0), .faq(fee.id))
        let region = FAQEntry(question: "哪些地区适用？", keywords: ["包邮"], answer: "配送页有完整说明。")
        XCTAssertNil(make(lines, [fee, region]).match("这个包邮吗", excludingMain: 0))
    }

    func testSharedQuestionSkeletonAndExactDuplicatesAbstain() {
        let one = FAQEntry(question: "配送范围有哪些？", answer: "原文甲。")
        let two = FAQEntry(question: "配送范围有哪些？", answer: "原文乙。")
        XCTAssertNil(make([], [one, two]).match("配送范围有哪些？", excludingMain: 0))
        let fee = FAQEntry(question: "运费多少？", keywords: ["运费"], answer: "参见结算页。")
        XCTAssertNil(make([], [fee]).match("运会是多少", excludingMain: 0))
    }

    func testFrequentTermsInMainDoNotHideIndexedQuestionOrUniqueParagraph() {
        let faq = FAQEntry(question: "邮费怎么计算？", keywords: ["包邮"], answer: "请看订单。")
        let paragraphs = (0..<150).map { "第\($0)场的包邮规则以页面为准。" } + ["拆下锁扣，擦拭内侧。"]
        let index = make(paragraphs, [faq])
        XCTAssertNil(index.match("包邮规则", excludingMain: 0))
        XCTAssertEqual(index.match("这个包邮吗", excludingMain: 0), .faq(faq.id))
        XCTAssertEqual(index.match("聊聊锁扣", excludingMain: 0), .paragraph(150))
    }

    func testSpokenSourceUsesOnlyTheLatestBodyPassage() {
        let faq = FAQEntry(question: "样本怎样归档？", answer: "编号写作 Café－４２，之后装入灰盒。")
        let index = make(["开场。", "清晨到北岸测站采集岩芯，随后启程。"], [faq])
        let passage = "测站采集岩芯"
        XCTAssertEqual(index.spokenSource(passage), .paragraph(1))
        XCTAssertNil(index.spokenSource(String(passage.dropLast())))
        XCTAssertNil(index.spokenSource(passage + "接下来换话题"))
        let revised = passage + String(repeating: "嗯", count: 80) + "ＣＡＦＥ\u{301}，４２！"
        XCTAssertEqual(index.spokenSource(revised), .faq(faq.id))
        XCTAssertNil(index.match("ＣＡＦＥ，４２！", excludingMain: 0, faqOnly: true))
    }

    func testSpokenSourceIncludesMainAndOtherAnswersWhenCheckingSharedPassages() {
        let common = "冰芯沿北岸转运"
        let first = FAQEntry(question: "在哪里集合？", answer: common + "，抵达码头系好缆绳。")
        let second = FAQEntry(question: "第二程走哪里？", answer: "第二程也从这里开始，" + common)
        XCTAssertNil(make(["开场先提到" + common], [first]).spokenSource(common))
        for questions in [[first, second], [second, first]] {
            let index = make([], questions)
            XCTAssertNil(index.spokenSource(common))
            XCTAssertNil(index.spokenSource("抵达码头系好缆绳" + common))
            XCTAssertEqual(index.spokenSource("抵达码头系好缆绳"), .faq(first.id))
        }
        XCTAssertEqual(make([common + common]).spokenSource(common), .paragraph(0))
    }

    func testSpokenSourceRejectsKeywordsQuestionsAndRepetitiveFiller() {
        let keyword = "深海声呐探测器"
        let question = "港内潮位怎样测量"
        let faq = FAQEntry(question: question, keywords: [keyword], answer: keyword + "装在船尾护栏。")
        let index = make([question + "。涂层涂层涂层。这个我们可以。"], [faq])
        for speech in ["", "声呐", keyword, "我刚才提到" + keyword, question, "涂层涂层涂层", "这个我们可以"] {
            XCTAssertNil(index.spokenSource(speech), speech)
        }
        XCTAssertEqual(index.spokenSource("装在船尾护栏"), .faq(faq.id))
    }

    func testOldCumulativeSpeechCannotSelectAnEarlierSource() {
        let faq = FAQEntry(question: "包装是什么材质？", keywords: ["纸盒"], answer: "见包装说明。")
        let index = make([], [faq])
        let filler = String(repeating: "嗯", count: 1000)
        XCTAssertNil(index.match("这个用纸盒吗" + filler, excludingMain: 0))
        XCTAssertEqual(index.match(filler + "这个用纸盒吗", excludingMain: 0), .faq(faq.id))
    }
}
