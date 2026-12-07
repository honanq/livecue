import XCTest
import UIKit
import CueCore
@testable import LiveCue

@MainActor
final class DoubleTapTextHitTests: XCTestCase {
    private func pane() -> ReadingCardsScrollView {
        let view = ReadingCardsScrollView()
        view.frame = CGRect(x: 0, y: 0, width: 370, height: 280)
        return view
    }

    private func apply(_ view: ReadingCardsScrollView, _ cards: [CueCard], offset: Int = 0,
                       follow: Bool = false, revision: Int = 0, parked: Bool = false, font: Double = 24) {
        view.apply(cards: cards, fontSize: font, mainOffset: offset, activeOffset: offset, activeAnswerID: nil,
                   followEnabled: follow, followRevision: revision, reduceMotion: true, isParked: parked)
        view.layoutIfNeeded()
    }

    private func glyphPoint(_ card: ReadingCardView, range: NSRange, in pane: ReadingCardsScrollView) -> CGPoint {
        let text = card.textView, manager = text.layoutManager
        manager.ensureLayout(for: text.textContainer)
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let rect = manager.boundingRect(forGlyphRange: glyphs, in: text.textContainer)
        return text.convert(CGPoint(x: rect.midX + text.textContainerInset.left,
                                    y: rect.midY + text.textContainerInset.top), to: pane)
    }

    private func guide(_ card: ReadingCardView, offset: Int, in pane: ReadingCardsScrollView) -> CGFloat {
        let line = card.readingLineRect(normalizedOffset: offset)
        return min(pane.contentSize.height - pane.bounds.height, max(0, card.frame.minY + line.minY - pane.bounds.height / 3))
    }

    func testReverseMapHandlesIgnoredScalarsGraphemesAndFoldingExpansion() {
        let emoji = "👩🏽‍💻", accent = "e\u{301}"
        let raw = emoji + "Ａ，" + accent + "ß\r\n中！"
        let map = CueTextUTF16Map(raw), source = raw as NSString
        for unit in 0..<emoji.utf16.count { XCTAssertEqual(map.normalizedOffset(atUTF16: unit), 0) }
        XCTAssertEqual(map.normalizedOffset(atUTF16: source.range(of: "Ａ").location), 0)
        XCTAssertEqual(map.normalizedOffset(atUTF16: source.range(of: "，").location), 1)
        XCTAssertEqual(map.normalizedOffset(atUTF16: source.range(of: accent).location + 1), 1)
        XCTAssertEqual(map.normalizedOffset(atUTF16: source.range(of: "ß").location), 2)
        let last = CueText.normalized(raw).count - 1
        for unit in source.range(of: "\r\n").location..<source.length {
            XCTAssertEqual(map.normalizedOffset(atUTF16: unit), last)
        }
        // Removing the space joins both Jamo into one normalized Character.
        let joined = CueTextUTF16Map("\u{1100} \u{1161}中")
        XCTAssertEqual(joined.normalizedOffset(atUTF16: 2), 0)
        XCTAssertEqual(joined.normalizedOffset(atUTF16: 3), 1)
        XCTAssertNil(map.normalizedOffset(atUTF16: -1))
        XCTAssertNil(map.normalizedOffset(atUTF16: source.length))
        XCTAssertNil(CueTextUTF16Map(" ？！👩🏽‍💻").normalizedOffset(atUTF16: 1))
    }

    func testActualGlyphHitsIncludeInteriorSpaceButNotBlankLinesOrMargins() {
        let raw = "甲，👩🏽‍💻乙 丙\r\n\r\n丁！"
        let cards = [CueCard(id: "text", text: raw, isAnswer: false), CueCard(id: "next", text: "下一段", isAnswer: false)]
        let view = pane()
        apply(view, cards)
        let card = view.cardViews[0], text = card.textView
        text.textContainerInset = UIEdgeInsets(top: 9, left: 15, bottom: 7, right: 11)
        text.textContainer.lineFragmentPadding = 4
        apply(view, cards, font: 25)
        var offsets: [Int] = []
        view.onSeek = { id, offset in
            XCTAssertEqual(id, "text")
            offsets.append(offset)
            return false // The model rejected a stale card: the pane must stay in manual mode.
        }
        let source = raw as NSString
        for label in ["甲", "，", "👩🏽‍💻", "乙", " ", "丙", "丁", "！"] {
            XCTAssertFalse(view.seekFromTap(at: glyphPoint(card, range: source.range(of: label), in: view)))
        }
        let expected = [0, 1, 1, 1, 2, 2, 3, 3]
        XCTAssertEqual(offsets, expected)
        let first = glyphPoint(card, range: source.range(of: "甲"), in: view)
        let lineTail = CGPoint(x: card.frame.maxX - 28, y: first.y)
        let blank = glyphPoint(card, range: NSRange(location: source.range(of: "\r\n\r\n").location + 2, length: 2), in: view)
        for point in [lineTail, blank, CGPoint(x: card.frame.minX + 1, y: first.y),
                      CGPoint(x: first.x, y: card.frame.maxY + 4)] {
            XCTAssertFalse(view.seekFromTap(at: point))
        }
        XCTAssertEqual(offsets, expected, "No callback for clear space or cards' gutters")
        XCTAssertEqual(text.textStorage.string, raw)
    }

    func testNativeDoubleTapAttachedOnceAndOnlyManualReadableCardCanSeek() throws {
        let view = pane(), card = CueCard(id: "topic", text: "甲乙", isAnswer: false)
        apply(view, [card], follow: true)
        let recognizers = (view.gestureRecognizers ?? []).compactMap { $0 as? UITapGestureRecognizer }
            .filter { type(of: $0) == UITapGestureRecognizer.self && $0.numberOfTapsRequired == 2 && $0.numberOfTouchesRequired == 1 }
        XCTAssertEqual(recognizers.count, 1)
        let tap = try XCTUnwrap(recognizers.first)
        XCTAssertTrue(tap.view === view)
        XCTAssertFalse(tap.cancelsTouchesInView)
        XCTAssertFalse(tap.delaysTouchesBegan)
        XCTAssertFalse(tap.delaysTouchesEnded)
        let point = glyphPoint(view.cardViews[0], range: NSRange(location: 1, length: 1), in: view)
        var calls = 0
        view.onSeek = { id, offset in
            calls += 1
            XCTAssertEqual(id, "topic"); XCTAssertEqual(offset, 1)
            return true
        }
        XCTAssertFalse(view.seekFromTap(at: point))
        apply(view, [card], follow: false)
        XCTAssertTrue(view.seekFromTap(at: point))
        XCTAssertFalse(view.seekFromTap(at: point))
        apply(view, [], revision: 1)
        XCTAssertFalse(view.seekFromTap(at: point))
        for raw in ["", "？！"] {
            apply(view, [CueCard(id: "empty", text: raw, isAnswer: false)], revision: 1)
            XCTAssertFalse(view.seekFromTap(at: point))
        }
        XCTAssertEqual(calls, 1)
    }

    func testScrolledPausedFAQSeeksImmediatelyAndDiscardsStalePanAndParkedSnapshot() async {
        let raw = String(repeating: "甲乙丙丁", count: 110)
        let faq = CueCard(id: "faq", text: raw, isAnswer: true), view = pane()
        apply(view, [faq], offset: 30, follow: true, parked: true)
        let card = view.cardViews[0], target = 235
        var oldPanCalls = 0
        view.onManualScroll = { oldPanCalls += 1 }
        view.scrollViewWillBeginDragging(view)
        let point = glyphPoint(card, range: NSRange(location: target, length: 1), in: view)
        view.setContentOffset(CGPoint(x: 0, y: point.y - view.bounds.height + 20), animated: false)
        XCTAssertTrue(view.bounds.contains(point))
        view.onSeek = { id, offset in
            XCTAssertEqual(id, "faq"); XCTAssertEqual(offset, target)
            return true
        }
        XCTAssertTrue(view.seekFromTap(at: point))
        XCTAssertFalse(view.isFollowPaused)
        XCTAssertEqual(view.contentOffset.y, guide(card, offset: target, in: view), accuracy: 1)
        apply(view, [faq], offset: 30, follow: false, parked: true)
        XCTAssertEqual(view.contentOffset.y, guide(card, offset: target, in: view), accuracy: 1)
        let stale = glyphPoint(card, range: NSRange(location: target, length: 1), in: view)
        XCTAssertFalse(view.seekFromTap(at: stale), "The stale snapshot must not re-enable manual mode")
        // Recognition may already have advanced when the first post-seek snapshot arrives.
        apply(view, [faq], offset: target + 37, follow: true, revision: 1, parked: true)
        XCTAssertEqual(view.contentOffset.y, guide(card, offset: target + 37, in: view), accuracy: 1)
        var newPanCalls = 0
        view.onManualScroll = { newPanCalls += 1 }
        view.scrollViewWillBeginDragging(view)
        let drained = expectation(description: "Main queue processed both drag callbacks")
        DispatchQueue.main.async { drained.fulfill() }
        await fulfillment(of: [drained], timeout: 1)
        XCTAssertEqual(oldPanCalls, 0)
        XCTAssertEqual(newPanCalls, 1)
    }

    func testUpcomingGlyphAnchorsBeforeAndAfterPromotionWithoutReplayingOldOffset() throws {
        let view = pane()
        let old = CueCard(id: "old", text: "本段内容", isAnswer: false)
        let next = CueCard(id: "upcoming", text: String(repeating: "天地方圆", count: 120), isAnswer: false)
        apply(view, [old, next])
        let card = view.cardViews[1], target = 257
        let point = glyphPoint(card, range: NSRange(location: target, length: 1), in: view)
        view.setContentOffset(CGPoint(x: 0, y: point.y - 30), animated: false)
        view.onSeek = { id, offset in
            XCTAssertEqual(id, next.id); XCTAssertEqual(offset, target)
            return true
        }
        XCTAssertTrue(view.seekFromTap(at: point))
        let optimistic = guide(card, offset: target, in: view)
        XCTAssertEqual(view.contentOffset.y, optimistic, accuracy: 1)
        apply(view, [old, next], offset: 2)
        XCTAssertEqual(view.contentOffset.y, optimistic, accuracy: 1)
        apply(view, [next], offset: target, follow: true, revision: 1)
        XCTAssertTrue(view.cardViews.first === card)
        XCTAssertEqual(view.contentOffset.y, guide(card, offset: target, in: view), accuracy: 1)
        XCTAssertLessThan(view.contentOffset.y, optimistic)
        apply(view, [old, next], offset: 2, revision: 0)
        XCTAssertTrue(view.cardViews.first === card, "A late pre-seek snapshot must not undo promotion")
        XCTAssertEqual(view.contentOffset.y, guide(card, offset: target, in: view), accuracy: 1)
        let text = card.textView.textStorage
        XCTAssertEqual(text.string, next.text)
        let read = try XCTUnwrap(text.attribute(.foregroundColor, at: target - 1, effectiveRange: nil) as? UIColor)
        let unread = try XCTUnwrap(text.attribute(.foregroundColor, at: target, effectiveRange: nil) as? UIColor)
        XCTAssertLessThan(read.cgColor.alpha, unread.cgColor.alpha)
    }
}
