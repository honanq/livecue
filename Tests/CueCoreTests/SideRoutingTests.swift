import Foundation
import XCTest
@testable import CueCore

final class SideRoutingTests: XCTestCase {
    private let opening = "蓝鲸潜入深海"
    private let continuation = "珊瑚群落映出银色微光"
    private let nextLine = "秋季迁徙路线经过冰原峡谷随后抵达北岸"
    private let sideLine = "  水晶标本摆在展柜中央。\n荧光矿脉沿岩层延伸，尾端刻着编号。  "
    private let stamp = FAQEntry(question: "彗星邮戳在哪里领取", keywords: ["彗星邮戳"],
                                 answer: "  彗星邮戳由观测站盖印，再用松脂封蜡妥善保存。  ")
    private let wax = FAQEntry(question: "松脂封蜡如何保存", keywords: ["松脂封蜡"], answer: "封好以后放在干燥的木箱里。")

    private func engine(main: String? = nil, progress: CueProgress = CueProgress(), waxKeyword: Bool = true) -> CueEngine {
        let lines = [main ?? opening + continuation, nextLine, sideLine]
        var wax = self.wax
        if !waxKeyword { wax.keywords = [] }
        let document = ScriptDocument(title: "天文展览", mainText: lines.joined(separator: "\n\n"), questions: [stamp, wax])
        return CueEngine(document: document, progress: progress)
    }

    func testMixedMainAndNaturalQuestionOpenOriginalAnswerAtZero() {
        let reader = engine(waxKeyword: false)
        let id = UUID()
        let speech = opening + "这张明信片能盖彗星邮戳吗"
        let deck = reader.mainCards(count: 4)
        reader.ingest(speech, segmentID: id)
        XCTAssertEqual(reader.progress, CueProgress(mainOffset: opening.count))
        XCTAssertEqual(reader.secondaryCard?.text, stamp.answer)
        XCTAssertEqual(reader.secondaryCard?.isAnswer, true)
        XCTAssertEqual(reader.activeAnswerID, stamp.id)
        XCTAssertEqual(reader.secondaryOffset, 0)
        XCTAssertEqual(reader.activeOffset, 0)
        XCTAssertEqual(reader.mainCards(count: 4), deck)
        XCTAssertEqual(reader.cards(count: 4), [reader.secondaryCard!] + deck.prefix(3))
        reader.ingest(speech + "？", segmentID: id)
        XCTAssertEqual(reader.secondaryOffset, 0)

        let resumed = String(continuation.prefix(4))
        let full = speech + stamp.answer + resumed
        reader.ingest(full, segmentID: id)
        XCTAssertNil(reader.secondaryCard)
        XCTAssertEqual(reader.activeOffset, opening.count + resumed.count)
        for partial in [full, full + "嗯", full + "嗯嗯"] { reader.ingest(partial, segmentID: id) }
        XCTAssertNil(reader.secondaryCard)
        XCTAssertEqual(reader.progress.mainOffset, opening.count + resumed.count)
    }

    func testUnfinishedAnswerReturnsOnMainContinuationInSamePartial() {
        let reader = engine(progress: CueProgress(mainOffset: opening.count, cycle: 3))
        let id = UUID()
        reader.ask("能盖彗星邮戳吗")
        let prefix = "彗星邮戳由观测站盖印"
        reader.ingest(prefix, segmentID: id)
        XCTAssertEqual(reader.secondaryOffset, prefix.count)
        XCTAssertEqual(reader.progress, CueProgress(mainOffset: opening.count, cycle: 3))
        let resumed = String(continuation.prefix(5))
        reader.ingest(prefix + "再用" + resumed, segmentID: id)
        XCTAssertNil(reader.secondaryCard)
        XCTAssertEqual(reader.progress, CueProgress(mainOffset: opening.count + resumed.count, cycle: 3))
        reader.ingest(prefix + "再用" + continuation, segmentID: id)
        XCTAssertEqual(reader.progress, CueProgress(mainIndex: 1, cycle: 3))
    }

    func testGrowingMiddleOfAnotherParagraphFollowsWithoutMovingMain() {
        let reader = engine(progress: CueProgress(mainOffset: opening.count))
        let id = UUID()
        var speech = ""
        let middle = "荧光矿脉沿岩层延伸"
        for letter in middle {
            speech.append(letter)
            reader.ingest(speech, segmentID: id)
        }
        XCTAssertEqual(reader.secondaryCard?.text, sideLine)
        XCTAssertEqual(reader.secondaryCard?.isAnswer, false)
        XCTAssertNil(reader.activeAnswerID)
        XCTAssertEqual(reader.progress, CueProgress(mainOffset: opening.count))
        XCTAssertEqual(reader.secondaryOffset, "水晶标本摆在展柜中央".count + middle.count)
        let stableID = reader.secondaryCard?.id
        reader.ingest(speech + "尾端刻着编号" + continuation, segmentID: id)
        XCTAssertNil(reader.secondaryCard)
        XCTAssertEqual(reader.progress, CueProgress(mainIndex: 1))
        reader.ingest("聊聊荧光矿脉", segmentID: UUID())
        XCTAssertEqual(reader.secondaryCard?.id, stableID)
        reader.next()
        XCTAssertNil(reader.secondaryCard)
        XCTAssertEqual(reader.progress, CueProgress(mainIndex: 1))
    }

    func testSecondaryStaysPinnedThroughUnconfiguredTopicsAndUnalignedPartials() {
        let reader = engine(waxKeyword: false)
        let id = UUID()
        let question = "彗星邮戳在哪里领取"
        reader.ingest(question, segmentID: id)
        let card = reader.secondaryCard
        XCTAssertEqual(card?.text, stamp.answer)
        // An unconfigured topic also appears in the current answer.
        let unrelated = question + "松脂封蜡"
        reader.ingest(unrelated, segmentID: id)
        XCTAssertEqual(reader.secondaryCard, card)
        XCTAssertEqual(reader.secondaryOffset, 0)
        let answer = CueText.normalized(stamp.answer)
        var partial = unrelated
        for letter in answer {
            partial.append(letter)
            reader.ingest(partial, segmentID: id)
            if partial != unrelated + answer { XCTAssertEqual(reader.secondaryCard, card) }
        }
        XCTAssertNil(reader.secondaryCard)
        reader.ingest(partial + "。", segmentID: id)
        reader.ingest(partial + "嗯", segmentID: id)
        XCTAssertNil(reader.secondaryCard)
        reader.ingest(partial + "嗯松脂封蜡如何保存", segmentID: id)
        XCTAssertEqual(reader.activeAnswerID, wax.id)
        XCTAssertEqual(reader.progress, CueProgress())
    }

    func testManualDismissalFencesRetractedAndRetiredPartialsButAllowsNewTopic() {
        let reader = engine()
        let old = UUID(), new = UUID()
        let question = "这张明信片能盖彗星邮戳吗"
        reader.ingest(question, segmentID: old)
        XCTAssertEqual(reader.activeAnswerID, stamp.id)
        reader.returnToMain()
        reader.ingest("这张明信片", segmentID: old)
        reader.ingest(question + "嗯", segmentID: old)
        reader.ingest("刚才" + question + "嗯", segmentID: old)
        XCTAssertNil(reader.secondaryCard)
        reader.ingest("松脂封蜡怎么保存", segmentID: new)
        XCTAssertEqual(reader.activeAnswerID, wax.id)
        reader.next()
        reader.ingest(question + "彗星邮戳", segmentID: old)
        XCTAssertNil(reader.secondaryCard)
        XCTAssertEqual(reader.progress, CueProgress())
    }

    func testWeakCommonCharacterDoesNotConsumeGrowingTopic() {
        let reader = engine(main: opening + "彗核穿越冬季夜空随后消失")
        let id = UUID()
        var speech = opening
        reader.ingest(speech, segmentID: id)
        for letter in "彗星邮戳在哪里领取" {
            speech.append(letter)
            reader.ingest(speech, segmentID: id)
        }
        XCTAssertEqual(reader.activeAnswerID, stamp.id)
        XCTAssertEqual(reader.secondaryOffset, 0)
        XCTAssertEqual(reader.progress.mainOffset, opening.count)
    }

    func testConfiguredMainKeywordOpensAnswerAcrossGrowingPartials() {
        let literal = "彗星邮戳装在紫色展柜之中"
        let reader = engine(main: literal)
        let id = UUID()
        var speech = ""
        for letter in literal {
            speech.append(letter)
            reader.ingest(speech, segmentID: id)
            if speech == "彗星邮戳" { XCTAssertEqual(reader.activeAnswerID, stamp.id) }
            XCTAssertNil(reader.notice)
        }
        XCTAssertNil(reader.secondaryCard)
        XCTAssertEqual(reader.progress, CueProgress(mainIndex: 1))
    }

    func testNextMainOpeningKeepsHandoffPriorityEvenWhenPartialsGrowSlowly() {
        let reader = engine()
        let id = UUID()
        var speech = opening
        reader.ingest(speech, segmentID: id)
        for letter in nextLine.prefix(10) {
            speech.append(letter)
            reader.ingest(speech, segmentID: id)
            XCTAssertNil(reader.secondaryCard)
        }
        XCTAssertEqual(reader.progress.mainIndex, 1)
        XCTAssertGreaterThanOrEqual(reader.progress.mainOffset, 8)
    }

    func testUnknownDirectQuestionClearsOnMainOrReliableSideTopic() {
        let reader = engine()
        let id = UUID()
        reader.ingest("窗外落着细雨", segmentID: id)
        XCTAssertNil(reader.notice)
        let unknown = "窗外落着细雨这里能租雨伞吗"
        reader.ingest(unknown, segmentID: id)
        XCTAssertNotNil(reader.notice)
        XCTAssertNil(reader.secondaryCard)
        reader.ingest(unknown + opening, segmentID: id)
        XCTAssertNil(reader.notice)
        XCTAssertEqual(reader.progress.mainOffset, opening.count)
        let explicit = "请问云海变色正常吗"
        reader.ingest(explicit, segmentID: UUID())
        XCTAssertNotNil(reader.notice)
        reader.ingest("荧光矿脉沿岩层延伸", segmentID: UUID())
        XCTAssertNil(reader.notice)
        XCTAssertEqual(reader.secondaryCard?.text, sideLine)
        reader.ingest("今晚阳台上能看到流星么", segmentID: UUID())
        XCTAssertNil(reader.notice)
        XCTAssertEqual(reader.secondaryCard?.text, sideLine)
    }
}
