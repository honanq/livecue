import XCTest
import SwiftUI
import CueCore
@testable import LiveCue

@MainActor
final class WholeScriptFollowScreenTests: XCTestCase {
    func testLongPressOnLastParagraphBeyondThreePreloadedCardsSetsLiveCursor() async throws {
        let before = "最后一座展柜里，𠮷野留下的印章清晰可见。\n接下来"
        let spoken = "观察铜镜背面的花纹"
        let ending = "再沿着外圈看看工匠刻下的名字。"
        let last = before + spoken + ending
        let paragraphs = (1...16).map { "第\($0)号展柜。请看旁边的说明牌。" } + [last]
        let doc = ScriptDocument(title: "全馆讲解", mainText: paragraphs.joined(separator: "\n\n"))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let defaults = UserDefaults.standard
        let previousBatch = defaults.object(forKey: "cue.batchSize")
        let model = AppModel(libraryDirectory: directory)
        defer {
            model.pauseAndSave()
            if let previousBatch { defaults.set(previousBatch, forKey: "cue.batchSize") }
            else { defaults.removeObject(forKey: "cue.batchSize") }
            try? FileManager.default.removeItem(at: directory)
        }
        model.batchSize = 3
        model.upsert(doc)
        XCTAssertEqual(model.cards.count, 3)
        XCTAssertEqual(model.browseCards.map(\.text), paragraphs)

        let host = UIHostingController(rootView: PrompterView(model: model))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        func lookup(_ v: UIView, _ id: String) -> ReadingCardsScrollView? {
            if let pane = v as? ReadingCardsScrollView, pane.accessibilityIdentifier == id { return pane }
            for child in v.subviews { if let match = lookup(child, id) { return match } }
            return nil
        }
        let appeared = await eventually { lookup(window, "livecue.mainCards")?.cardViews.first?.card.text == paragraphs[0] }
        XCTAssertTrue(appeared)
        let pane = try XCTUnwrap(lookup(window, "livecue.mainCards"))
        XCTAssertNil(lookup(window, "livecue.secondaryCards"))
        func hasHold(_ v: UIView) -> Bool {
            (v.gestureRecognizers ?? []).contains { r in
                guard let hold = r as? UILongPressGestureRecognizer else { return false }
                return hold.isEnabled && hold.numberOfTouchesRequired == 1 && abs(hold.minimumPressDuration - 1) < 0.001
            }
        }
        XCTAssertTrue(hasHold(pane))
        let saved = model.progress
        pane.scrollViewWillBeginDragging(pane)
        let reachedEnd = await eventually {
            pane.layoutIfNeeded()
            pane.setContentOffset(CGPoint(x: 0, y: max(0, pane.contentSize.height - pane.bounds.height)), animated: false)
            pane.setNeedsLayout(); pane.layoutIfNeeded()
            return pane.cardViews.contains { $0.card.text == last && pane.bounds.intersects($0.frame) }
        }
        XCTAssertTrue(reachedEnd)
        XCTAssertEqual(model.progress, saved, "Browsing alone must not consume the script")
        let view = try XCTUnwrap(pane.cardViews.first { $0.card.text == last })
        let manager = view.textView.layoutManager
        manager.ensureLayout(for: view.textView.textContainer)
        let glyph = manager.glyphIndexForCharacter(at: before.utf16.count)
        let rect = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: view.textView.textContainer)
        let point = view.textView.convert(CGPoint(x: rect.midX, y: rect.midY), to: pane)
        pane.setContentOffset(CGPoint(x: 0, y: min(max(0, point.y - pane.bounds.height / 3), max(0, pane.contentSize.height - pane.bounds.height))), animated: false)
        pane.scrollViewDidEndDragging(pane, willDecelerate: false)
        let promoted = await eventually { !pane.isFollowPaused && pane.cardViews.first?.card.text == last }
        XCTAssertTrue(promoted)
        let liveText = try XCTUnwrap(pane.cardViews.first?.textView)
        let liveManager = liveText.layoutManager
        let liveGlyph = liveManager.glyphIndexForCharacter(at: before.utf16.count)
        let liveRect = liveManager.boundingRect(forGlyphRange: NSRange(location: liveGlyph, length: 1), in: liveText.textContainer)
        let livePoint = liveText.convert(CGPoint(x: liveRect.midX, y: liveRect.midY), to: pane)
        XCTAssertTrue(pane.bounds.contains(livePoint))
        XCTAssertTrue(pane.seekFromLongPress(at: livePoint))
        let start = CueText.normalized(before).count
        XCTAssertEqual(model.progress, CueProgress(mainIndex: 16, mainOffset: start))
        XCTAssertFalse(model.speech.isListening)
        let followed = await eventually { !pane.isFollowPaused && pane.cardViews.first?.card.text == last }
        XCTAssertTrue(followed)
        let deliver = try XCTUnwrap(model.speech.onTranscript), segment = UUID()
        deliver(spoken, segment)
        XCTAssertEqual(model.progress, CueProgress(mainIndex: 16, mainOffset: start + CueText.normalized(spoken).count))
        deliver(spoken + ending, segment)
        XCTAssertEqual(model.progress, CueProgress(cycle: 2))
    }

    func testBrowseFromMiddleKeepsVisibleLineAndMaterializesOnlyNearbyParagraphs() throws {
        let rows = (0..<300).map { CueCard(id: "row-\($0)", text: "第\($0)段。木桥旁的铜钟静静挂在梁上。", isAnswer: false) }
        let pane = ReadingCardsScrollView()
        pane.frame = CGRect(x: 0, y: 0, width: 350, height: 320)
        let live = Array(rows[157...159])
        pane.apply(cards: live, fontSize: 32, mainOffset: 2, activeOffset: 0, activeAnswerID: nil,
                   followEnabled: true, followRevision: 0, reduceMotion: true, browseCards: rows)
        pane.layoutIfNeeded()
        let middle = try XCTUnwrap(pane.cardViews.first)
        let y = middle.frame.minY - pane.contentOffset.y
        pane.scrollViewWillBeginDragging(pane)
        pane.layoutIfNeeded()
        XCTAssertTrue(pane.cardViews.contains(where: { $0 === middle }))
        XCTAssertEqual(middle.frame.minY - pane.contentOffset.y, y, accuracy: 1)
        XCTAssertLessThan(pane.cardViews.count, 30)
        pane.setContentOffset(.zero, animated: false)
        pane.setNeedsLayout(); pane.layoutIfNeeded()
        XCTAssertEqual(pane.cardViews.first?.card, rows.first)
        for _ in 0..<3 {
            pane.setContentOffset(CGPoint(x: 0, y: pane.contentSize.height - pane.bounds.height), animated: false)
            pane.setNeedsLayout(); pane.layoutIfNeeded()
        }
        XCTAssertEqual(pane.cardViews.last?.card, rows.last)
        XCTAssertLessThan(pane.cardViews.count, 30)
    }

    func testMainHoldAlsoSeeksDuringAutomaticFollowAndIgnoresTheCardMargin() throws {
        let card = CueCard(id: "row", text: "从这里观察木雕细节。", isAnswer: false)
        let pane = ReadingCardsScrollView()
        pane.frame = CGRect(x: 0, y: 0, width: 390, height: 280)
        pane.apply(cards: [card], fontSize: 28, mainOffset: 0, activeOffset: 0, activeAnswerID: nil,
                   followEnabled: true, followRevision: 0, reduceMotion: true, browseCards: [card])
        pane.layoutIfNeeded()
        let view = try XCTUnwrap(pane.cardViews.first)
        let text = view.textView, manager = text.layoutManager
        manager.ensureLayout(for: text.textContainer)
        let glyph = manager.glyphIndexForCharacter(at: 3)
        let r = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: text.textContainer)
        let point = text.convert(CGPoint(x: r.midX, y: r.midY), to: pane)
        var hits = [Int]()
        pane.onSeek = { id, offset in XCTAssertEqual(id, card.id); hits.append(offset); return true }
        XCTAssertFalse(pane.seekFromTap(at: point))
        XCTAssertFalse(pane.seekFromLongPress(at: CGPoint(x: 0, y: point.y)))
        XCTAssertTrue(pane.seekFromLongPress(at: point))
        XCTAssertEqual(hits, [3])
    }

    private func eventually(_ ready: () -> Bool) async -> Bool {
        for _ in 0..<80 {
            if ready() { return true }
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        return ready()
    }
}
