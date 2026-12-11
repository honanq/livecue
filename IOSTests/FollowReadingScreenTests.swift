import XCTest
import SwiftUI
import CueCore
@testable import LiveCue

@MainActor
final class FollowReadingScreenTests: XCTestCase {
    func testPartialTranscriptMovesVisibleCardAndThenShowsNextParagraph() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = AppModel(libraryDirectory: directory)
        defer {
            model.pauseAndSave()
            try? FileManager.default.removeItem(at: directory)
        }
        let main = "欢迎来到我们的直播间。" + String(repeating: "这段话要连续读过几行，观察下一句出现的位置。", count: 12)
        let next = "现在已经切换到下一段原文。"
        model.upsert(ScriptDocument(title: "跟读回归", mainText: main + "\n\n" + next))

        let screen = UIHostingController(rootView: PrompterView(model: model))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = screen
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let appeared = await eventually { self.scroll(in: screen.view)?.cardViews.first?.card.text == main }
        XCTAssertTrue(appeared)
        let scroll = try XCTUnwrap(self.scroll(in: screen.view))
        XCTAssertGreaterThan(scroll.bounds.height, 0)

        // Feed the same cumulative callback that SpeechListener delivers, including one ASR error.
        let deliver = try XCTUnwrap(model.speech.onTranscript)
        let segment = UUID()
        let transcription = CueText.normalized(main).replacingOccurrences(of: "欢迎", with: "欢饮")
        deliver(String(transcription.prefix(80)), segment)
        let moved = await eventually { scroll.contentOffset.y > 0 && scroll.cardViews.first?.card.text == main }
        XCTAssertTrue(moved, "The active card must move before a paragraph completes")
        XCTAssertNotNil(model.lastMatchAt)
        for count in stride(from: 120, to: transcription.count, by: 40) {
            deliver(String(transcription.prefix(count)), segment)
        }
        deliver(transcription, segment)
        let turned = await eventually { scroll.cardViews.first?.card.text == next && scroll.contentOffset.y <= 1 }
        XCTAssertTrue(turned, "The next paragraph should be visible at its beginning")
    }

    private func scroll(in view: UIView, identifier: String? = nil) -> ReadingCardsScrollView? {
        if let result = view as? ReadingCardsScrollView, identifier == nil || result.accessibilityIdentifier == identifier { return result }
        for child in view.subviews {
            if let result = scroll(in: child, identifier: identifier) { return result }
        }
        return nil
    }

    private func eventually(_ predicate: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if predicate() { return true }
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        return predicate()
    }
}
