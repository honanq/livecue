import XCTest
@testable import CueCore

final class TolerantReadingTests: XCTestCase {
    private let second = "接下来我们看一下包装上的标记。"

    private func make(_ source: String) -> CueEngine {
        CueEngine(document: ScriptDocument(title: "试读", mainText: source + "\n\n" + second))
    }

    func testSeveralSubstitutionsAndAnOmittedParticleInShortPartials() {
        let source = "这款杯子的外壁光滑，拿起来也很轻便，平时清理起来非常方便。"
        let spoken = "这款杯子外壁光华拿起来也挺轻便平时清洗起来特别方便"
        let reader = make(source)
        let id = UUID()
        var partial = ""
        var highestOffset = 0
        for character in spoken {
            partial.append(character)
            reader.ingest(partial, segmentID: id)
            if reader.progress.mainIndex == 0 { highestOffset = max(highestOffset, reader.progress.mainOffset) }
        }
        XCTAssertGreaterThan(highestOffset, 10)
        XCTAssertEqual(reader.mainCards(count: 3).first?.text, second)
    }

    func testMostlyMatchingShortClauseWithAdjacentDifferentCharacters() {
        let reader = make("这款杯子外壳坚硬，握感舒适。")
        reader.ingest("这款杯子外层结实握感舒适", segmentID: UUID())
        XCTAssertEqual(reader.progress.mainIndex, 1)
    }

    func testDroppedOpeningAndSeveralSmallChangesStillComplete() {
        let reader = make("那么今天来看看杯盖，转动上面的圆环，就可以轻松打开。")
        reader.ingest("今天来看看瓶盖转动上边的圆环就可以轻轻打开", segmentID: UUID())
        XCTAssertEqual(reader.progress.mainIndex, 1)
    }

    func testOneChangedFinalWordAfterASRHasAlreadyConfirmedThePrefix() {
        let reader = make("如果你还有疑问，可以把想问的内容发出来吧。")
        let id = UUID()
        let prefix = "如果你还有疑问可以把想问的内容发出来"
        reader.ingest(prefix, segmentID: id)
        XCTAssertEqual(reader.progress.mainIndex, 0)
        reader.ingest(prefix + "哦", segmentID: id)
        XCTAssertEqual(reader.progress.mainIndex, 1)
    }

    func testMajorityAgreementCanSpanMoreThanSixErrorsInOneUpdate() {
        let text = "我们先把正面的图案展示给大家看清楚，然后再来看杯底的刻字，接着用手握住把手，最后把它放回桌面上。"
        var chars = Array(CueText.normalized(text))
        for index in [1, 6, 11, 16, 21, 26, 31, 36] { chars[index] = "嗯" }
        let reader = make(text)
        reader.ingest(String(chars), segmentID: UUID())
        XCTAssertEqual(reader.progress.mainIndex, 1)
    }

    func testShortCoincidenceOrUnspokenDistinctTailCannotCompleteCard() {
        let source = "这款杯子适合摆在书桌，结尾还要说清楚标签编号。"
        let reader = make(source)
        let partial = "这款杯子适合摆在书桌"
        let id = UUID()
        reader.ingest(partial, segmentID: id)
        reader.ingest(partial + "哎有朋友来了聊聊今天各地天气", segmentID: id)
        XCTAssertEqual(reader.progress.mainIndex, 0)
        XCTAssertEqual(reader.mainCards(count: 3).first?.text, source)
        XCTAssertLessThan(reader.progress.mainOffset, CueText.normalized(source).count)
    }
}
