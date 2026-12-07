import XCTest
import SwiftUI
import CueCore
@testable import LiveCue

@MainActor
final class DoubleTapFollowScreenTests: XCTestCase {
    func testMainTapAfterBrowsingContinuesAtSelectedCharacterInSameParagraph() async throws {
        let opening = "走进展厅先看墙上的地图。"
        let before = opening + String(repeating: "沿着𠮷野河走过石桥，抬头就看见山顶。", count: 10) + "\n仔细"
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

            let point = try browse(pane, toUTF16: before.utf16.count)
            let browsedY = pane.contentOffset.y
            // Let the queued manual-scroll notification reach SwiftUI before seeking.
            await drainDragNotification()
            XCTAssertTrue(pane.isFollowPaused)
            XCTAssertEqual(model.progress.mainOffset, initial)
            XCTAssertTrue(pane.seekFromTap(at: point))
            XCTAssertEqual(model.progress, CueProgress(mainIndex: 0, mainOffset: offset))
            await assertFollowing(pane, card: card.card, at: offset)
            let selectedY = pane.contentOffset.y
            XCTAssertGreaterThan(selectedY, browsedY)

            deliver(opening + spoken, segment)
            let continued = offset + CueText.normalized(spoken).count
            XCTAssertEqual(model.progress, CueProgress(mainIndex: 0, mainOffset: continued))
            await assertFollowing(pane, card: card.card, at: continued)
            XCTAssertGreaterThan(pane.contentOffset.y, selectedY)
        }
    }

    func testTapReactivatesParkedAnswerAndPendingManualCallbackDoesNotDisableFollow() async throws {
        let bookmarkText = "蓝色车厢经过横跨山谷的铁桥，驶向远处的火车站，乘客正在看窗外的葡萄园。"
        let main = bookmarkText + "列车穿过隧道以后就到海边。"
        let answerOpening = "清洗镜头要先拆下黑色滤镜。"
        let before = answerOpening + String(repeating: "用干净的软刷轻轻扫去浮尘。", count: 12) + "\n随后"
        let spoken = "取出柔软的镜头纸，从玻璃中心向外慢慢擦拭，最后盖好防尘罩。"
        let faq = FAQEntry(question: "如何清洗镜头？", answer: before + spoken + "不要触碰镀膜。")
        let offset = CueText.normalized(before).count
        let doc = ScriptDocument(title: "沿途摄影", mainText: main + "\n\n山脚的村庄到了。", questions: [faq])
        try await withScreen(doc) { model, window in
            let deliver = try XCTUnwrap(model.speech.onTranscript)
            let segment = UUID()
            deliver(bookmarkText, segment)
            let saved = model.progress
            XCTAssertEqual(saved.mainOffset, CueText.normalized(bookmarkText).count)
            model.answer(faq.id)
            let partial = bookmarkText + answerOpening
            deliver(partial, segment)
            model.returnToMain()
            XCTAssertFalse(model.isReadingSecondary)
            let parked = try XCTUnwrap(model.secondaryCard)
            XCTAssertEqual(model.secondaryOffset, CueText.normalized(answerOpening).count)
            let mainPane = try await displayedPane("livecue.mainCards", text: main, in: window)
            let side = try await displayedPane("livecue.secondaryCards", text: faq.answer, in: window)
            let mainCard = try XCTUnwrap(model.cards.first)
            await assertFollowing(mainPane, card: mainCard, at: saved.mainOffset)
            await assertFollowing(side, card: parked, at: model.secondaryOffset)
            let mainY = mainPane.contentOffset.y

            // No yield: the drag delegate's queued callback is still pending when the tap wins.
            let point = try browse(side, toUTF16: before.utf16.count)
            XCTAssertTrue(side.seekFromTap(at: point))
            XCTAssertTrue(model.isReadingSecondary)
            XCTAssertEqual(model.progress, saved)
            XCTAssertEqual(model.secondaryCard, parked)
            XCTAssertEqual(model.secondaryOffset, offset)
            deliver(partial, segment) // Redelivery must not undo the explicit selection.
            await drainDragNotification()
            XCTAssertEqual(model.secondaryOffset, offset)
            await assertFollowing(side, card: parked, at: offset)
            let selectedY = side.contentOffset.y

            deliver(partial + spoken, segment)
            let continued = offset + CueText.normalized(spoken).count
            XCTAssertTrue(model.isReadingSecondary)
            XCTAssertEqual(model.secondaryCard, parked)
            XCTAssertEqual(model.secondaryOffset, continued)
            await assertFollowing(side, card: parked, at: continued)
            XCTAssertGreaterThan(side.contentOffset.y, selectedY)
            XCTAssertEqual(model.progress, saved)
            XCTAssertEqual(mainPane.contentOffset.y, mainY, accuracy: 2)

            model.returnToMain()
            let mainWords = "列车穿过隧道以后"
            deliver(partial + spoken + mainWords, segment)
            XCTAssertFalse(model.isReadingSecondary)
            XCTAssertEqual(model.progress.mainOffset, saved.mainOffset + mainWords.count)
            await assertFollowing(mainPane, card: mainCard, at: model.progress.mainOffset)
            XCTAssertEqual(model.secondaryCard, parked)
            XCTAssertEqual(model.secondaryOffset, continued)
            await assertFollowing(side, card: parked, at: continued)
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
    private func browse(_ pane: ReadingCardsScrollView, toUTF16 index: Int) throws -> CGPoint {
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
        let y = text.convert(center, to: pane).y - pane.bounds.height * 0.75
        pane.setContentOffset(CGPoint(x: 0, y: min(max(0, y), max(0, pane.contentSize.height - pane.bounds.height))), animated: false)
        pane.scrollViewDidEndDragging(pane, willDecelerate: false)
        XCTAssertTrue(pane.isFollowPaused)
        XCTAssertGreaterThan(pane.contentOffset.y, 0)
        let point = text.convert(center, to: pane)
        XCTAssertTrue(pane.bounds.contains(point), "Tap must land on a visible glyph after the drag")
        return point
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
