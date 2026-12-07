import Foundation
import XCTest
@testable import CueCore

final class CueEngineTests: XCTestCase {
    private let a = "今天介绍我们的保温水杯"
    private let b = "接下来说明清洗保养方法"
    private let c = "最后感谢各位朋友的陪伴"

    private func make(_ lines: [String]? = nil, faq: [FAQEntry] = []) -> CueEngine {
        CueEngine(document: ScriptDocument(title: "不朗读的标题", mainText: (lines ?? [a, b, c]).joined(separator: "\n\n"), questions: faq))
    }

    func testRollingCountClampsAndStableIDs() {
        let engine = make()
        XCTAssertEqual(engine.cards(count: -9).count, 3)
        XCTAssertEqual(engine.cards(count: 4).count, 4)
        XCTAssertEqual(engine.cards(count: 99).count, 5)
        let before = engine.cards(count: 5)
        XCTAssertEqual(before.map(\.text), [a, b, c, a, b])
        XCTAssertEqual(Set(before.map(\.id)).count, 5)
        engine.next()
        XCTAssertEqual(engine.cards(count: 3)[0].id, before[1].id)
        XCTAssertEqual(engine.cards(count: 3)[0].text, b)
    }

    func testSingleParagraphLoopsWithUniqueIDs() {
        let engine = make([a])
        XCTAssertEqual(Set(engine.cards(count: 5).map(\.id)).count, 5)
        engine.next()
        XCTAssertEqual(engine.progress, CueProgress(cycle: 2))
        engine.previous()
        XCTAssertEqual(engine.progress, CueProgress())
    }

    func testManualNavigationAndRestart() {
        let engine = make()
        engine.previous()
        XCTAssertEqual(engine.progress, CueProgress())
        engine.next(); engine.next(); engine.next()
        XCTAssertEqual(engine.progress, CueProgress(cycle: 2))
        engine.previous()
        XCTAssertEqual(engine.progress, CueProgress(mainIndex: 2))
        engine.restart()
        XCTAssertEqual(engine.progress, CueProgress())
    }

    func testInvalidPersistedProgressIsClamped() {
        let document = ScriptDocument(title: "", mainText: a)
        let negative = CueEngine(document: document, progress: CueProgress(mainIndex: -5, mainOffset: -7, cycle: -2))
        XCTAssertEqual(negative.progress, CueProgress())
        let high = CueEngine(document: document, progress: CueProgress(mainIndex: Int.max, mainOffset: Int.max, cycle: Int.max))
        XCTAssertEqual(high.progress.mainIndex, 0)
        XCTAssertEqual(high.progress.mainOffset, CueText.normalized(a).count - 1)
        XCTAssertEqual(high.cards(count: 5).count, 5)
        XCTAssertEqual(Set(high.cards(count: 5).map(\.id)).count, 5)
        high.next()
        XCTAssertEqual(high.progress.cycle, Int.max)
    }

    func testEmptyAndPunctuationOnlyDocumentsDoNotCrash() {
        for text in ["", "\n \n", "！！！"] {
            let engine = make([text])
            engine.ingest("任意内容", segmentID: UUID())
            engine.next(); engine.previous(); engine.restart()
            XCTAssertEqual(engine.progress, CueProgress())
        }
        XCTAssertTrue(make([""]).cards(count: 3).isEmpty)
    }

    func testCumulativePartialsProgressBeforeFinal() {
        let engine = make()
        let id = UUID()
        engine.ingest("今天", segmentID: id)
        XCTAssertEqual(engine.progress.mainOffset, 0)
        engine.ingest("今天介绍我们", segmentID: id)
        XCTAssertEqual(engine.progress.mainOffset, 6)
        XCTAssertEqual(engine.progress.mainIndex, 0)
        engine.ingest(a, segmentID: id)
        XCTAssertEqual(engine.progress, CueProgress(mainIndex: 1))
    }

    func testPunctuationCaseAndWidthDoNotChangeRawCards() {
        let raw = "  Ｈｅｌｌｏ，世界！123  "
        let engine = make([raw, b])
        XCTAssertEqual(engine.cards(count: 3)[0].text, raw)
        engine.ingest("HELLO 世界 123", segmentID: UUID())
        XCTAssertEqual(engine.progress.mainIndex, 1)
    }

    func testUnspokenTailNeverExhaustsCard() {
        let engine = make()
        let id = UUID()
        let prefix = String(a.dropLast(2))
        engine.ingest(prefix, segmentID: id)
        XCTAssertEqual(engine.progress.mainIndex, 0)
        XCTAssertEqual(engine.progress.mainOffset, CueText.normalized(prefix).count)
        engine.ingest(prefix + "谢谢大家", segmentID: id)
        XCTAssertEqual(engine.progress.mainIndex, 0)
        engine.ingest(prefix + "谢谢大家水杯", segmentID: id)
        XCTAssertEqual(engine.progress.mainIndex, 1)
    }

    func testRepeatedCommonOpeningDoesNotSkipTheUniqueTail() {
        let engine = make(["欢迎大家今天讲水杯材质", "欢迎大家今天讲产品价格"])
        let id = UUID()
        engine.ingest("欢迎大家今天讲", segmentID: id)
        for text in ["欢迎大家今天讲", "欢迎大家今天讲欢迎大家今天讲", "欢迎大家今天讲欢迎大家今天讲产品价格"] {
            engine.ingest(text, segmentID: id)
        }
        XCTAssertEqual(engine.progress.mainIndex, 0)
        XCTAssertEqual(engine.progress.cycle, 1)
    }

    func testNoGlobalJumpOrUpcomingCardSkip() {
        let engine = make()
        engine.ingest(c, segmentID: UUID())
        XCTAssertEqual(engine.progress, CueProgress())
        engine.ingest(b, segmentID: UUID())
        XCTAssertEqual(engine.progress, CueProgress())
    }

    func testDuplicatePartialDoesNotRepeatLoop() {
        let engine = make([a])
        let id = UUID()
        engine.ingest(a, segmentID: id)
        XCTAssertEqual(engine.progress.cycle, 2)
        for _ in 0..<100 { engine.ingest(a + "！", segmentID: id) }
        XCTAssertEqual(engine.progress.cycle, 2)
        engine.ingest(a + a, segmentID: id)
        XCTAssertEqual(engine.progress.cycle, 3)
        engine.ingest(a + a, segmentID: id)
        XCTAssertEqual(engine.progress.cycle, 3)
    }

    func testOneCallbackCannotReplayMultipleLaps() {
        let engine = make([a])
        let id = UUID()
        engine.ingest(a + a + a, segmentID: id)
        XCTAssertEqual(engine.progress.cycle, 2)
        engine.ingest(a + a + a + "嗯", segmentID: id)
        XCTAssertEqual(engine.progress.cycle, 2)
    }

    func testAtMostThreeCardsPerCallback() {
        let lines = [a, b, c, "还有一段新的原文内容", "结束之前再次说明规则"]
        let engine = make(lines)
        let id = UUID()
        engine.ingest(lines.joined(), segmentID: id)
        XCTAssertEqual(engine.progress.mainIndex, 3)
        engine.ingest(lines.joined() + "嗯", segmentID: id)
        XCTAssertEqual(engine.progress.mainIndex, 3)
    }

    func testEmptyNewSegmentDoesNotRetireActiveSegment() {
        let engine = make()
        let id = UUID()
        engine.ingest("今天介绍我们", segmentID: id)
        engine.ingest("", segmentID: UUID())
        engine.ingest("！！！", segmentID: UUID())
        engine.ingest(a, segmentID: id)
        XCTAssertEqual(engine.progress.mainIndex, 1)
    }

    func testRetiredSegmentCallbacksCannotMoveProgress() {
        let engine = make()
        let old = UUID(), new = UUID()
        engine.ingest("今天介绍我们", segmentID: old)
        engine.ingest("的保温水杯", segmentID: new)
        XCTAssertEqual(engine.progress.mainIndex, 1)
        engine.ingest(a + b + c, segmentID: old)
        XCTAssertEqual(engine.progress.mainIndex, 1)
    }

    func testTailEvidenceContinuesAcrossRecognitionSegments() {
        let engine = make()
        engine.ingest(String(a.dropLast(2)), segmentID: UUID())
        engine.ingest(String(a.suffix(2)), segmentID: UUID())
        XCTAssertEqual(engine.progress.mainIndex, 1)
    }

    func testSameTranscriptWithNewIDDoesNotReplay() {
        let engine = make([a])
        engine.ingest(a, segmentID: UUID())
        engine.ingest(a, segmentID: UUID())
        XCTAssertEqual(engine.progress.cycle, 2)
        engine.ingest(a + "嗯", segmentID: UUID())
        XCTAssertEqual(engine.progress.cycle, 2)
    }

    func testRevisionWithInsertedPrefixPreservesFreshSuffix() {
        let engine = make()
        let id = UUID()
        engine.ingest("今天介绍我们", segmentID: id)
        engine.ingest("嗯" + a, segmentID: id)
        XCTAssertEqual(engine.progress.mainIndex, 1)
    }

    func testShrinkingAndCorrectedOldTranscriptDoesNotReplay() {
        let engine = make([a])
        let id = UUID()
        engine.ingest(a, segmentID: id)
        engine.ingest(String(a.dropLast(3)), segmentID: id)
        engine.ingest(a, segmentID: id)
        XCTAssertEqual(engine.progress.cycle, 2)
        engine.ingest("刚才" + a, segmentID: id)
        XCTAssertEqual(engine.progress.cycle, 2)
    }

    func testSmallRecognitionOmissionNeedsLongExactAnchor() {
        let engine = make(["甲乙丙丁戊己庚辛壬癸天地玄黄", b])
        let id = UUID()
        engine.ingest("甲乙丙丁", segmentID: id)
        XCTAssertEqual(engine.progress.mainOffset, 4)
        engine.ingest("甲乙丙丁己庚辛", segmentID: id)
        XCTAssertEqual(engine.progress.mainOffset, 4)
        engine.ingest("甲乙丙丁己庚辛壬癸天地玄黄", segmentID: id)
        XCTAssertEqual(engine.progress.mainIndex, 1)
    }

    func testManualNextFencesAlreadyRecognizedText() {
        let engine = make([a, a, c])
        let id = UUID()
        engine.ingest("今天介绍我们", segmentID: id)
        engine.next()
        engine.ingest(a, segmentID: id)
        XCTAssertEqual(engine.progress.mainIndex, 1)
        XCTAssertEqual(engine.progress.mainOffset, 0)
    }

    func testFreshRestartCommandFiresExactlyOncePerOccurrence() {
        let engine = make()
        let id = UUID()
        engine.next()
        engine.ingest("从头再讲一", segmentID: id)
        XCTAssertEqual(engine.progress.mainIndex, 1)
        engine.ingest("从头再讲一遍", segmentID: id)
        XCTAssertEqual(engine.progress, CueProgress())
        engine.ingest("从头再讲一遍" + a, segmentID: id)
        XCTAssertEqual(engine.progress.mainIndex, 1)
        engine.ingest("从头再讲一遍" + a + "嗯", segmentID: id)
        XCTAssertEqual(engine.progress.mainIndex, 1)
        engine.ingest("从头再讲一遍" + a + "嗯从头再讲一遍", segmentID: id)
        XCTAssertEqual(engine.progress, CueProgress())
    }

    func testFAQPreservesPartialMainAndShowsOnlyOriginal() {
        let faq = FAQEntry(question: "运费多少", keywords: ["运费", "包邮"], answer: "  全国包邮，偏远地区请咨询。  ")
        let engine = make(faq: [faq])
        let id = UUID()
        engine.ingest("今天介绍我们", segmentID: id)
        let saved = engine.progress
        let mainID = engine.cards(count: 3)[0].id
        engine.ask("请问运费怎么计算")
        XCTAssertEqual(engine.activeAnswerID, faq.id)
        XCTAssertEqual(engine.progress, saved)
        XCTAssertEqual(engine.cards(count: 4)[0].text, faq.answer)
        XCTAssertTrue(engine.cards(count: 4)[0].isAnswer)
        XCTAssertEqual(engine.cards(count: 4)[1].id, mainID)
        engine.next()
        XCTAssertNil(engine.activeAnswerID)
        XCTAssertEqual(engine.progress, saved)
        engine.ingest("今天介绍我们的保温水杯", segmentID: id)
        XCTAssertEqual(engine.progress.mainIndex, 1)
    }

    func testAutomaticAnswerCompletionResumesExactMainOffset() {
        let faq = FAQEntry(question: "运费多少", keywords: ["运费"], answer: "全国包邮无需额外费用")
        let engine = make(faq: [faq])
        let id = UUID()
        engine.ingest("今天介绍我们", segmentID: id)
        engine.ingest("今天介绍我们有人问运费多少", segmentID: id)
        XCTAssertEqual(engine.activeAnswerID, faq.id)
        XCTAssertEqual(engine.progress.mainOffset, 6)
        engine.ingest("今天介绍我们有人问运费多少" + faq.answer + "的保温水杯", segmentID: id)
        XCTAssertNil(engine.activeAnswerID)
        XCTAssertEqual(engine.progress.mainIndex, 1)
    }

    func testRhetoricalQuestionsDoNotAutomaticallyTriggerFAQ() {
        let faq = FAQEntry(question: "为什么保温", keywords: ["保温"], answer: "保温来自杯体结构")
        let line = "为什么保温因为采用双层结构"
        let engine = make([line, b], faq: [faq])
        engine.ingest(line, segmentID: UUID())
        XCTAssertNil(engine.activeAnswerID)
        XCTAssertEqual(engine.progress.mainIndex, 1)
    }

    func testLiteralExplicitQuestionInCurrentScriptRemainsNarration() {
        let faq = FAQEntry(question: "运费多少", keywords: ["运费"], answer: "全国包邮无需额外费用")
        let line = "有人问运费多少我们接着说明"
        let engine = make([line, b], faq: [faq])
        let id = UUID()
        for partial in ["有人问", "有人问运费", line] { engine.ingest(partial, segmentID: id) }
        XCTAssertNil(engine.activeAnswerID)
        XCTAssertNil(engine.notice)
        XCTAssertEqual(engine.progress.mainIndex, 1)
    }

    func testPartialExplicitQuestionCanResolveLater() {
        let faq = FAQEntry(question: "运费多少", keywords: ["运费"], answer: "原文答案不被改写")
        let engine = make(faq: [faq])
        let id = UUID()
        engine.ingest("观众问", segmentID: id)
        XCTAssertNil(engine.activeAnswerID)
        engine.ingest("观众问运", segmentID: id)
        XCTAssertNil(engine.activeAnswerID)
        engine.ingest("观众问运费多少", segmentID: id)
        XCTAssertEqual(engine.activeAnswerID, faq.id)
        engine.next()
        engine.ingest("观众问运费多少嗯", segmentID: id)
        XCTAssertNil(engine.activeAnswerID)
    }

    func testUnknownQuestionHasNoticeNeverInventedAnswer() {
        let faq = FAQEntry(question: "运费多少", keywords: ["运费"], answer: "原文包邮答案")
        let engine = make(faq: [faq])
        engine.ask("可以用于医疗治疗吗")
        XCTAssertNotNil(engine.notice)
        XCTAssertNil(engine.activeAnswerID)
        XCTAssertEqual(engine.cards(count: 3).map(\.text), [a, b, c])
        engine.clearNotice()
        XCTAssertNil(engine.notice)
        engine.ingest("请问可以用于医疗治疗吗", segmentID: UUID())
        XCTAssertNotNil(engine.notice)
        engine.returnToMain()
        XCTAssertNil(engine.notice)
        XCTAssertEqual(engine.progress, CueProgress())
    }

    func testUnknownAutomaticQuestionCanBecomeKnownOnRevision() {
        let faq = FAQEntry(question: "运费多少", keywords: ["运费"], answer: "原文包邮答案")
        let engine = make(faq: [faq])
        let id = UUID()
        engine.ingest("请问运会是多少", segmentID: id)
        XCTAssertNotNil(engine.notice)
        engine.ingest("请问运费是多少", segmentID: id)
        XCTAssertEqual(engine.activeAnswerID, faq.id)
        XCTAssertNil(engine.notice)
    }

    func testAmbiguousKeywordsDeclineInsteadOfSelectingArbitrarily() {
        let one = FAQEntry(question: "如何配送", keywords: ["配送"], answer: "原文甲")
        let two = FAQEntry(question: "配送范围", keywords: ["配送"], answer: "原文乙")
        let engine = make(faq: [one, two])
        engine.ask("配送情况")
        XCTAssertNil(engine.activeAnswerID)
        XCTAssertNotNil(engine.notice)
        engine.ask("配送范围")
        XCTAssertEqual(engine.activeAnswerID, two.id)
    }

    func testSwitchingAnswersDoesNotOverwriteMainReturnPoint() {
        let one = FAQEntry(question: "第一问", answer: "第一条原文答案")
        let two = FAQEntry(question: "第二问", answer: "第二条原文答案")
        let engine = make(faq: [one, two])
        engine.ingest("今天介绍我们", segmentID: UUID())
        let saved = engine.progress
        engine.answer(one.id)
        engine.answer(two.id)
        XCTAssertEqual(engine.activeAnswerID, two.id)
        XCTAssertEqual(engine.progress, saved)
        engine.returnToMain()
        XCTAssertEqual(engine.progress, saved)
        engine.answer(UUID())
        XCTAssertNil(engine.activeAnswerID)
        XCTAssertNotNil(engine.notice)
    }
}
