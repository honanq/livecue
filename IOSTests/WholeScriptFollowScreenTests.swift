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
        let secondary = try XCTUnwrap(lookup(window, "livecue.secondaryCards"))
        func hasHold(_ v: UIView) -> Bool {
            (v.gestureRecognizers ?? []).contains { r in
                guard let hold = r as? UILongPressGestureRecognizer else { return false }
                return hold.isEnabled && hold.numberOfTouchesRequired == 1 && abs(hold.minimumPressDuration - 1) < 0.001
            }
        }
        XCTAssertTrue(hasHold(pane)); XCTAssertFalse(hasHold(secondary))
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
        pane.setContentOffset(CGPoint(x: 0, y: min(max(0, point.y - pane.bounds.height / 2), max(0, pane.contentSize.height - pane.bounds.height))), animated: false)
        pane.scrollViewDidEndDragging(pane, willDecelerate: false)
        XCTAssertTrue(pane.bounds.contains(point))
        XCTAssertTrue(pane.seekFromLongPress(at: point))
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

    private func eventually(_ ready: () -> Bool) async -> Bool {
        for _ in 0..<80 {
            if ready() { return true }
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        return ready()
    }
}
