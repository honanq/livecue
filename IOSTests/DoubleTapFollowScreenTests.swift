import XCTest
import SwiftUI
import CueCore
@testable import LiveCue

@MainActor
final class DoubleTapFollowScreenTests: XCTestCase {
    func testReleaseResumesAtPreviewedLineAndKeepsFollowingTheSpeech() async throws {
        let opening = "走进展厅先看墙上的地图。"
        let before = opening + String(repeating: "沿着𠮷野河走过石桥，抬头就看见山顶。", count: 10) + "\n"
        let spoken = "观察铜镜背面的白鹤花纹，再沿外圈寻找工匠刻下的名字。"
        let main = before + spoken + "离开展柜前记得检查下方的年代表。"
        let offset = CueText.normalized(before).count
        let doc = ScriptDocument(title: "展厅", mainText: main + "\n\n出口处提供明信片。")
        try await withScreen(doc) { model, window in
            let pane = try await displayedPane("livecue.mainCards", text: main, in: window)
            let card = try XCTUnwrap(pane.cardViews.first)
            let deliver = try XCTUnwrap(model.speech.onTranscript)
            let segment = UUID()
            deliver(opening, segment)
            let initial = CueText.normalized(opening).count
            XCTAssertEqual(model.progress.mainOffset, initial)
            await assertFollowing(pane, card: card.card, at: initial)

            try browse(pane, toUTF16: before.utf16.count)
            await drainDragNotification()
            XCTAssertTrue(pane.isFollowPaused)
            XCTAssertEqual(model.progress.mainOffset, initial)
            let storage = card.textView.textStorage
            let gray = try XCTUnwrap(storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)
            let next = try XCTUnwrap(storage.attribute(.foregroundColor, at: before.utf16.count, effectiveRange: nil) as? UIColor)
            XCTAssertLessThan(gray.cgColor.alpha, next.cgColor.alpha)
            let releaseY = pane.contentOffset.y
            var predicted = CGPoint(x: 0, y: releaseY + 350)
            pane.scrollViewWillEndDragging(pane, withVelocity: CGPoint(x: 0, y: 3), targetContentOffset: &predicted)
            XCTAssertEqual(predicted.y, releaseY, accuracy: 1)
            pane.scrollViewDidEndDragging(pane, willDecelerate: true)
            XCTAssertFalse(pane.isFollowPaused)
            XCTAssertEqual(model.progress, CueProgress(mainIndex: 0, mainOffset: offset))
            await assertFollowing(pane, card: card.card, at: offset)
            let selectedY = pane.contentOffset.y

            deliver(opening + spoken, segment)
            let continued = offset + CueText.normalized(spoken).count
            XCTAssertEqual(model.progress, CueProgress(mainIndex: 0, mainOffset: continued))
            await assertFollowing(pane, card: card.card, at: continued)
            XCTAssertGreaterThan(pane.contentOffset.y, selectedY)
        }
    }

    private func drainDragNotification() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func withScreen(_ document: ScriptDocument, exercise: @MainActor (AppModel, UIWindow) async throws -> Void) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = AppModel(libraryDirectory: directory)
        model.upsert(document)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = UIHostingController(rootView: PrompterView(model: model))
        window.isHidden = false
        defer {
            window.isHidden = true
            model.pauseAndSave()
            try? FileManager.default.removeItem(at: directory)
        }
        window.layoutIfNeeded()
        try await exercise(model, window)
    }

    private func displayedPane(_ identifier: String, text: String, in window: UIWindow) async throws -> ReadingCardsScrollView {
        func lookup(_ view: UIView) -> ReadingCardsScrollView? {
            if let pane = view as? ReadingCardsScrollView, pane.accessibilityIdentifier == identifier { return pane }
            for child in view.subviews { if let pane = lookup(child) { return pane } }
            return nil
        }
        await wait("\(identifier) must display its script") {
            guard let pane = lookup(window), let card = pane.cardViews.first else { return false }
            return pane.bounds.height > 0 && card.textView.bounds.width > 0 && card.card.text == text
        }
        return try XCTUnwrap(lookup(window))
    }

    // Host test: check the installed recognizer and invoke its shared action entry, not synthetic touches.
    private func browse(_ pane: ReadingCardsScrollView, toUTF16 index: Int) throws {
        XCTAssertTrue((pane.gestureRecognizers ?? []).contains {
            guard let tap = $0 as? UITapGestureRecognizer else { return false }
            return tap.isEnabled && tap.numberOfTapsRequired == 2 && tap.numberOfTouchesRequired == 1
        })
        let text = try XCTUnwrap(pane.cardViews.first?.textView)
        let manager = text.layoutManager
        manager.ensureLayout(for: text.textContainer)
        let glyph = manager.glyphIndexForCharacter(at: index)
        let rect = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: text.textContainer)
        XCTAssertFalse(rect.isEmpty)
        let center = CGPoint(x: rect.midX + text.textContainerInset.left, y: rect.midY + text.textContainerInset.top)
        pane.scrollViewWillBeginDragging(pane)
        let y = text.convert(center, to: pane).y - pane.bounds.height / 3
        pane.setContentOffset(CGPoint(x: 0, y: min(max(0, y), max(0, pane.contentSize.height - pane.bounds.height))), animated: false)
        pane.setNeedsLayout(); pane.layoutIfNeeded()
        XCTAssertTrue(pane.isFollowPaused)
        XCTAssertGreaterThan(pane.contentOffset.y, 0)
    }

    private func assertFollowing(_ pane: ReadingCardsScrollView, card: CueCard, at offset: Int,
                                 file: StaticString = #filePath, line: UInt = #line) async {
        await wait("\(pane.accessibilityIdentifier ?? "Pane") must show offset \(offset) at its reading guide", file: file, line: line) {
            guard pane.window != nil, !pane.isFollowPaused, let view = pane.cardViews.first, view.card == card else { return false }
            let rect = view.convert(view.readingLineRect(normalizedOffset: offset), to: pane)
            let y = min(max(0, rect.minY - pane.bounds.height / 3), max(0, pane.contentSize.height - pane.bounds.height))
            return pane.bounds.intersects(rect) && abs(pane.contentOffset.y - y) < 2
        }
    }

    private func wait(_ message: String, file: StaticString = #filePath, line: UInt = #line, until ready: () -> Bool) async {
        for _ in 0..<100 {
            if ready() { return }
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertTrue(ready(), message, file: file, line: line)
    }
}
