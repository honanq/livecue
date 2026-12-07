import XCTest
import UIKit
import CueCore
@testable import LiveCue

@MainActor
final class ReadingCardsViewTests: XCTestCase {
    private let longText = String(repeating: "第一段原文讲解商品的真实使用方法，标点、换行和 emoji 👩🏽‍💻 都必须保留。", count: 80)

    private func makeView() -> ReadingCardsScrollView {
        let view = ReadingCardsScrollView()
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 560)
        return view
    }

    private func deck(_ text: String) -> [CueCard] {
        [CueCard(id: "first", text: text, isAnswer: false),
         CueCard(id: "second", text: "下一段原文。", isAnswer: false),
         CueCard(id: "third", text: "再下一段原文。", isAnswer: false)]
    }

    private func apply(_ view: ReadingCardsScrollView, cards: [CueCard], offset: Int = 0,
                       activeOffset: Int = 0, answer: UUID? = nil, follow: Bool = true,
                       revision: Int = 0, fontSize: Double = 32) {
        view.apply(cards: cards, fontSize: fontSize, mainOffset: offset,
                   activeOffset: activeOffset, activeAnswerID: answer,
                   followEnabled: follow, followRevision: revision, reduceMotion: true)
        view.layoutIfNeeded()
    }

    private func expectedOffset(_ view: ReadingCardsScrollView, offset: Int) -> CGFloat {
        let card = view.cardViews[0]
        let line = card.readingLineRect(normalizedOffset: offset)
        return min(max(0, view.contentSize.height - view.bounds.height),
                   max(0, card.frame.minY + line.minY - view.bounds.height / 3))
    }

    func testLongCardScrollsWithinSameIDUsingActualWrappedLine() {
        let view = makeView()
        let cards = deck(longText)
        apply(view, cards: cards)
        XCTAssertEqual(view.contentOffset.y, 0, accuracy: 0.5)
        apply(view, cards: cards, offset: 700)
        XCTAssertEqual(view.cardViews.first?.card.id, "first")
        XCTAssertGreaterThan(view.contentOffset.y, 0)
        XCTAssertEqual(view.contentOffset.y, expectedOffset(view, offset: 700), accuracy: 1)
        XCTAssertEqual(view.cardViews[0].textView.textStorage.string, longText)
        XCTAssertFalse(view.cardViews[0].textView.isScrollEnabled)
    }

    func testOffsetsOnSameReadingLineDoNotRepositionScroll() {
        let view = makeView()
        let cards = deck(longText)
        apply(view, cards: cards)
        let card = view.cardViews[0]
        let offset = (200..<300).first {
            card.readingLineRect(normalizedOffset: $0) == card.readingLineRect(normalizedOffset: $0 + 1)
        }!
        apply(view, cards: cards, offset: offset)
        let y = view.contentOffset.y
        // Simulate a small system adjustment: same-line progress must not snap it back.
        view.setContentOffset(CGPoint(x: 0, y: y + 3), animated: false)
        apply(view, cards: cards, offset: offset + 1)
        XCTAssertEqual(view.contentOffset.y, y + 3, accuracy: 0.5)
    }

    func testNextCardReturnsToTopEvenWithFollowPaused() {
        let view = makeView()
        let cards = deck(longText)
        apply(view, cards: cards, offset: 500)
        XCTAssertGreaterThan(view.contentOffset.y, 0)
        view.scrollViewWillBeginDragging(view)
        let next = Array(cards.dropFirst()) + [CueCard(id: "fourth", text: "第四段。", isAnswer: false)]
        apply(view, cards: next, follow: false)
        XCTAssertEqual(view.cardViews.first?.card.id, "second")
        XCTAssertEqual(view.cardViews.first?.frame.minY ?? -1, 4, accuracy: 0.5)
        XCTAssertEqual(view.contentOffset.y, 0, accuracy: 0.5)
        XCTAssertTrue(view.isFollowPaused)
    }

    func testUTF16MapPreservesEmojiAccentsPunctuationAndCRLF() {
        let family = "👨‍👩‍👧‍👦"
        let raw = family + "Ａ，e\u{301}🙂\r\n中！"
        let map = CueTextUTF16Map(raw)
        XCTAssertEqual(CueText.normalized(raw), "ae中")
        XCTAssertEqual(map.normalizedCount, CueText.normalized(raw).count)
        XCTAssertEqual(map.readUTF16Offset(-1), 0)
        XCTAssertEqual(map.readUTF16Offset(1), (family + "Ａ").utf16.count)
        XCTAssertEqual(map.readUTF16Offset(2), (family + "Ａ，e\u{301}").utf16.count)
        XCTAssertEqual(map.readUTF16Offset(Int.max), (family + "Ａ，e\u{301}🙂\r\n中").utf16.count)
        XCTAssertEqual(map.readingUTF16Offset(0), family.utf16.count)
        XCTAssertEqual(map.readingUTF16Offset(2), (family + "Ａ，e\u{301}🙂\r\n").utf16.count)
        XCTAssertEqual(map.readingUTF16Offset(Int.max), raw.utf16.count)
        for offset in 0...map.normalizedCount {
            let prefix = NSRange(location: 0, length: map.readUTF16Offset(offset))
            XCTAssertNotNil(Range(prefix, in: raw), "Never split a source grapheme or surrogate pair")
        }
        let joined = "\u{1100} \u{1161}"
        XCTAssertEqual(CueTextUTF16Map(joined).normalizedCount, CueText.normalized(joined).count)
    }

    func testStylingNeverRewritesSourceAndOnlyReadPrefixIsPale() {
        let view = makeView()
        let raw = "“Ａ，👩🏽‍💻e\u{301}！\r\n第二行\t原文　保持。”"
        let cards = deck(raw)
        apply(view, cards: cards, offset: 2)
        let card = view.cardViews[0]
        let storage = card.textView.textStorage
        XCTAssertEqual(storage.string, raw)
        let end = card.sourceMap.readUTF16Offset(2)
        let readColor = storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as! UIColor
        let unreadColor = storage.attribute(.foregroundColor, at: end, effectiveRange: nil) as! UIColor
        XCTAssertEqual(readColor.cgColor.alpha, 0.48, accuracy: 0.001)
        XCTAssertEqual(unreadColor.cgColor.alpha, 1, accuracy: 0.001)
        apply(view, cards: cards, offset: 3, fontSize: 42)
        XCTAssertEqual(card.textView.textStorage.string, raw)
        XCTAssertEqual(view.cardViews[1].textView.textStorage.string, cards[1].text)
    }

    func testInsertedAnswerUsesActiveOffsetWhileMainRetainsMainOffset() {
        let view = makeView()
        let answerID = UUID()
        let answer = CueCard(id: "answer-\(answerID)", text: longText, isAnswer: true)
        let cards = [answer] + deck(longText)
        apply(view, cards: cards, offset: 600, answer: answerID)
        XCTAssertEqual(view.contentOffset.y, 0, accuracy: 0.5)
        let main = view.cardViews[1].textView.textStorage
        let color = main.attribute(.foregroundColor, at: 0, effectiveRange: nil) as! UIColor
        XCTAssertEqual(color.cgColor.alpha, 0.48, accuracy: 0.001)
        let unreadAnswer = view.cardViews[0].textView.textStorage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as! UIColor
        XCTAssertEqual(unreadAnswer.cgColor.alpha, 1, accuracy: 0.001)
        apply(view, cards: cards, offset: 600, activeOffset: 400, answer: answerID)
        XCTAssertGreaterThan(view.contentOffset.y, 0)
        XCTAssertEqual(view.contentOffset.y, expectedOffset(view, offset: 400), accuracy: 1)
        let y = view.contentOffset.y
        apply(view, cards: cards, offset: 900, activeOffset: 400, answer: answerID)
        XCTAssertEqual(view.contentOffset.y, y, accuracy: 0.5)
        XCTAssertEqual(view.cardViews.map { $0.textView.textStorage.string }, cards.map(\.text))
    }

    func testManualDragPausesOnceAndRevisionResumesAtCurrentLine() async {
        let view = makeView()
        let cards = deck(longText)
        apply(view, cards: cards, offset: 300)
        let y = view.contentOffset.y
        let callback = expectation(description: "Deferred manual-scroll callback")
        var calls = 0
        view.onManualScroll = { calls += 1; callback.fulfill() }
        view.scrollViewWillBeginDragging(view)
        view.scrollViewWillBeginDragging(view)
        XCTAssertTrue(view.isFollowPaused)
        XCTAssertEqual(calls, 0, "Do not publish model state synchronously")
        apply(view, cards: cards, offset: 800)
        XCTAssertEqual(view.contentOffset.y, y, accuracy: 0.5)
        await fulfillment(of: [callback], timeout: 1)
        XCTAssertEqual(calls, 1)
        apply(view, cards: cards, offset: 800, follow: false)
        apply(view, cards: cards, offset: 800, revision: 1)
        XCTAssertFalse(view.isFollowPaused)
        XCTAssertEqual(view.contentOffset.y, expectedOffset(view, offset: 800), accuracy: 1)
        XCTAssertGreaterThan(view.contentOffset.y, y)
        XCTAssertEqual(calls, 1, "Programmatic follow must not report a manual drag")
    }

    func testRevisionFontAndResizeFollowCurrentLineAndRefreshHeightCache() {
        let view = makeView()
        let cards = deck(longText)
        apply(view, cards: cards, offset: 400)
        let card = view.cardViews[0]
        let initialHeight = card.frame.height
        view.setContentOffset(.zero, animated: false)
        apply(view, cards: cards, offset: 400, revision: 1)
        XCTAssertEqual(view.contentOffset.y, expectedOffset(view, offset: 400), accuracy: 1)
        XCTAssertGreaterThan(view.contentOffset.y, 0)
        apply(view, cards: cards, offset: 400, revision: 1, fontSize: 44)
        XCTAssertGreaterThan(card.frame.height, initialHeight)
        XCTAssertEqual(view.contentOffset.y, expectedOffset(view, offset: 400), accuracy: 1)
        let wideHeight = card.frame.height
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 430)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        XCTAssertGreaterThan(card.frame.height, wideHeight)
        XCTAssertEqual(view.contentOffset.y, expectedOffset(view, offset: 400), accuracy: 1)
        XCTAssertEqual(card.textView.textStorage.string, longText)
    }

    func testDisabledFollowKeepsManualPositionUntilResume() {
        let view = makeView()
        let cards = deck(longText)
        apply(view, cards: cards)
        apply(view, cards: cards, offset: 600, follow: false)
        XCTAssertEqual(view.contentOffset.y, 0, accuracy: 0.5)
        view.setContentOffset(CGPoint(x: 0, y: 100), animated: false)
        apply(view, cards: cards, offset: 900, follow: false)
        XCTAssertEqual(view.contentOffset.y, 100, accuracy: 0.5)
        apply(view, cards: cards, offset: 900, revision: 1)
        XCTAssertEqual(view.contentOffset.y, expectedOffset(view, offset: 900), accuracy: 1)
    }

    func testOpeningSecondPaneKeepsFirstPaneAtItsReadingPosition() {
        let view = makeView()
        let cards = deck(longText)
        apply(view, cards: cards, offset: 400)
        let savedY = view.contentOffset.y
        XCTAssertGreaterThan(savedY, 0)
        view.apply(cards: cards, fontSize: 32, mainOffset: 400, activeOffset: 0, activeAnswerID: nil,
                   followEnabled: true, followRevision: 0, reduceMotion: true, isParked: true)
        view.frame.size.height = 265
        view.setNeedsLayout()
        view.layoutIfNeeded()
        XCTAssertEqual(view.contentOffset.y, savedY, accuracy: 1)
        apply(view, cards: cards, offset: 445)
        XCTAssertEqual(view.contentOffset.y, expectedOffset(view, offset: 445), accuracy: 1)
    }

    func testDeckIsBoundedAndEmptyTextAndOffsetsAreSafe() {
        let view = makeView()
        let cards = (0..<7).map { CueCard(id: "card-\($0)", text: "", isAnswer: false) }
        apply(view, cards: cards, offset: Int.max)
        XCTAssertEqual(view.cardViews.count, 5)
        XCTAssertEqual(view.contentOffset.y, 0, accuracy: 0.5)
        apply(view, cards: [], offset: -10)
        XCTAssertTrue(view.cardViews.isEmpty)
        XCTAssertEqual(view.contentOffset.y, 0, accuracy: 0.5)
    }
}
