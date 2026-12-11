import XCTest
import CueCore

final class RetailSpeechTests: XCTestCase {
    private let leather = "先看帮面材质，样品用的是整张的头层牛皮，弯折以后能看到自然纹路。"
    private let sole = "再看鞋底工艺，底纹有防滑凹槽，下雨下雪时要小心。"
    private let size = "再聊选码，咱是标准皮鞋尺码，正码正拍，平时皮鞋穿40拍40，脚背高的参考这张表。"
    private let changed = "我们是标准的皮鞋尺码"

    private func make(_ lines: [String], start: Int = 0) -> CueEngine {
        CueEngine(document: ScriptDocument(title: "尺码演练", mainText: lines.joined(separator: "\n\n")),
                  progress: CueProgress(mainIndex: start), singleCard: true)
    }

    func testParaphraseOffersThirdParagraphBeforeNumbersEvenInCumulativePartials() throws {
        let reader = make([leather, sole, size]), segment = UUID()
        var speech = "帮面是头层牛皮"
        reader.ingest(speech, segmentID: segment)
        let held = reader.progress
        XCTAssertEqual(held.mainIndex, 0)
        XCTAssertEqual(held.mainOffset, CueText.normalized("先看帮面材质，样品用的是整张的头层牛皮").count)
        for ch in changed {
            speech.append(ch)
            reader.ingest(speech, segmentID: segment)
            XCTAssertEqual(reader.progress, held)
        }
        let first = try XCTUnwrap(reader.jumpSuggestion, "An extra 的 must not defer the suggestion until a numeric phrase")
        XCTAssertEqual(first.paragraphIndex, 2)
        XCTAssertEqual(first.offset, CueText.normalized("再聊选码，咱是标准皮鞋尺码").count)
        for part in ["正码正拍", "平时皮鞋穿40拍40"] {
            speech += part
            reader.ingest(speech, segmentID: segment)
            XCTAssertEqual(reader.progress, held)
            XCTAssertEqual(reader.jumpSuggestion?.id, first.id)
        }
        XCTAssertTrue(reader.confirmJump(first))
        XCTAssertEqual(reader.progress.mainIndex, 2)
        XCTAssertEqual(reader.progress.mainOffset, CueText.normalized("再聊选码咱是标准皮鞋尺码正码正拍平时皮鞋穿40拍40").count)
    }

    func testSpacedAndReorderedCluesCanOfferParagraphTenWithoutLongVerbatimRun() throws {
        let lines = ["店门已经打开", "漂亮的展台", "这一排是靴子", "窗边放着画册", leather,
                     sole, "纸箱内的赠品另放", "收纳时使用布袋", "颜色请对照色卡", size]
        for paraphrase in ["按标准来选皮鞋要看尺码", "尺码就照平常穿的皮鞋", "标准那一栏查自己的尺码", "标准皮靴尺码"] {
            let reader = make(lines, start: 4)
            let held = reader.progress
            reader.ingest(paraphrase, segmentID: UUID())
            let hint = try XCTUnwrap(reader.jumpSuggestion, paraphrase)
            XCTAssertEqual(hint.paragraphIndex, 9)
            XCTAssertEqual(reader.progress, held)
            XCTAssertTrue(reader.confirmJump(hint))
            XCTAssertEqual(reader.progress.mainIndex, 9)
        }
    }

    func testSharedFeaturesAndRepeatedFillerDoNotRaiseJumpOrShiftPosition() {
        let lines = ["聊聊柜台上摆着的样品", "甲款下雨下雪都能穿，脚感柔软舒服。", "乙款下雨下雪也能穿，感觉柔软舒服。", "冬靴按标准皮鞋尺码购买", "春鞋按标准皮鞋尺码购买"]
        for words in ["下雨下雪", "柔软舒服", "很柔软，也挺舒服", "我们是标准的皮鞋尺码", "我们大家可以这样"] {
            let reader = make(lines)
            reader.ingest(words, segmentID: UUID())
            XCTAssertNil(reader.jumpSuggestion, words)
            XCTAssertEqual(reader.progress, CueProgress(), words)
        }
    }

    func testPendingJumpSurvivesSharedFollowUpWithoutMovingBookmark() throws {
        let shared = "穿起来很柔软舒服"
        let reader = make([shared + "转过来看看鞋面", sole, "重新介绍标准皮鞋尺码" + shared + "接下来量脚长"])
        let id = UUID()
        reader.ingest(changed + "嗯怎么说呢", segmentID: id)
        let hint = try XCTUnwrap(reader.jumpSuggestion)
        reader.ingest(changed + "嗯怎么说呢" + shared, segmentID: id)
        XCTAssertEqual(reader.progress, CueProgress())
        XCTAssertEqual(reader.jumpSuggestion?.id, hint.id)
    }

    func testSkippingAnEntireUnreadCardStillNeedsTapAfterPreviousCardCompleted() throws {
        let reader = make([leather, sole, size]), id = UUID()
        reader.ingest(leather, segmentID: id)
        XCTAssertEqual(reader.progress, CueProgress(mainIndex: 1))
        reader.ingest(leather + changed, segmentID: id)
        let hint = try XCTUnwrap(reader.jumpSuggestion)
        XCTAssertEqual(hint.paragraphIndex, 2)
        XCTAssertEqual(reader.progress, CueProgress(mainIndex: 1))
        XCTAssertTrue(reader.confirmJump(hint))
        XCTAssertEqual(reader.progress.mainIndex, 2)
    }

    func testUniqueTwoCharacterSizeHintStaysAvailableUntilSelected() throws {
        let reader = make([leather, sole, size]), id = UUID()
        reader.ingest("尺码", segmentID: id)
        let early = try XCTUnwrap(reader.jumpSuggestion)
        XCTAssertEqual(early.paragraphIndex, 2)
        reader.ingest("尺码今天门外来了好几位朋友大家稍等一下", segmentID: id)
        XCTAssertEqual(reader.jumpSuggestion?.id, early.id)
        XCTAssertEqual(reader.progress, CueProgress())
        XCTAssertTrue(reader.confirmJump(early))
    }

    func testShortUnmatchedInterjectionDoesNotMakeExistingButtonFlashAway() throws {
        let reader = make([leather, sole, size]), id = UUID()
        reader.ingest(changed, segmentID: id)
        let pending = try XCTUnwrap(reader.jumpSuggestion)
        reader.ingest(changed + "嗯这个啊", segmentID: id)
        XCTAssertEqual(reader.jumpSuggestion?.id, pending.id)
        reader.ingest(changed + "嗯这个啊先看帮面材质", segmentID: id)
        XCTAssertEqual(reader.jumpSuggestion?.id, pending.id)
        reader.dismissJump()
        XCTAssertNil(reader.jumpSuggestion)
    }
}
