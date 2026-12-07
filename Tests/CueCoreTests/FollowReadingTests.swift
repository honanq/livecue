import Foundation
import XCTest
@testable import CueCore

final class FollowReadingTests: XCTestCase {
    private let first = "欢迎来到我的直播间，今天我们一起看看这款保温杯。"
    private let second = "接下来给大家展示杯盖结构，拿起来看看。"

    private func engine(_ text: String) -> CueEngine {
        CueEngine(document: ScriptDocument(title: "跟读练习", mainText: text + "\n\n" + second))
    }

    func testWrongOpeningCharacterAndIncrementalResultsStillTurnCard() {
        let reader = engine(first)
        let session = UUID()
        var partial = ""
        var madeProgress = false
        for character in "欢饮来到我的直播间今天我们一起看看这款保温杯" {
            partial.append(character)
            reader.ingest(partial, segmentID: session)
            if reader.activeOffset > 0 { madeProgress = true }
        }
        XCTAssertTrue(madeProgress)
        XCTAssertEqual(reader.cards(count: 4).first?.text, second)
    }

    func testInsertedFillerOmittedParticleAndFinalHomophone() {
        let reader = engine(first)
        reader.ingest("欢迎来到我直播间今天我们嗯一起看看这款保温悲", segmentID: UUID())
        XCTAssertEqual(reader.progress.mainIndex, 1)
    }

    func testDistinctiveMiddlePhraseReacquiresCurrentParagraph() {
        let reader = engine("有些朋友刚刚进来。今天展示锁扣如何打开，然后介绍清洗方法。")
        reader.ingest("今天展示锁扣如何打开", segmentID: UUID())
        XCTAssertEqual(reader.progress.mainIndex, 0)
        XCTAssertGreaterThan(reader.activeOffset, 8)
    }

    func testMissedTailCanHandoffWhenNextOpeningWasSpoken() {
        let reader = engine(first)
        let session = UUID()
        let prefix = "欢迎来到我的直播间今天我们一起看看"
        reader.ingest(prefix, segmentID: session)
        XCTAssertEqual(reader.progress.mainIndex, 0)
        reader.ingest(prefix + "嗯接下来给大家展示杯盖结构", segmentID: session)
        XCTAssertEqual(reader.progress.mainIndex, 1)
        XCTAssertGreaterThan(reader.activeOffset, 0)
    }

    func testSpokenNumberTracksOriginalDigitsAcrossPartials() {
        let text = "今天的价格是99元，大家看清楚。"
        let reader = engine(text)
        let session = UUID()
        reader.ingest("今天的价格是九十九", segmentID: session)
        XCTAssertEqual(reader.activeOffset, "今天的价格是99".count)
        XCTAssertEqual(reader.cards(count: 3).first?.text, text)
        reader.ingest("今天的价格是九十九元大家看清楚", segmentID: session)
        XCTAssertEqual(reader.progress.mainIndex, 1)
    }

    func testRestoreNearEndAndFinishRemainingTwoCharacters() {
        let doc = ScriptDocument(title: "旧稿进度", mainText: first + "\n\n" + second)
        let offset = CueText.normalized(first).count - 2
        let reader = CueEngine(document: doc, progress: CueProgress(mainOffset: offset))
        XCTAssertEqual(reader.progress.mainIndex, 0)
        reader.ingest("温杯", segmentID: UUID())
        XCTAssertEqual(reader.cards(count: 4).first?.text, second)
    }

    func testUnmatchedLongPrefixDoesNotBlindReaderToLatestSpeech() {
        let reader = engine(first)
        let unrelated = String(repeating: "啦", count: 360)
        let session = UUID()
        reader.ingest(unrelated, segmentID: session)
        XCTAssertEqual(reader.progress, CueProgress())
        reader.ingest(unrelated + first, segmentID: session)
        XCTAssertEqual(reader.progress.mainIndex, 1)
    }
}
