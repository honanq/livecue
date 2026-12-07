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

    func testSpokenQuestionScrollsSecondPaneAndVoiceSwitchesBackMidAnswer() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = AppModel(libraryDirectory: directory)
        defer {
            model.pauseAndSave()
            try? FileManager.default.removeItem(at: directory)
        }
        let opening = "今天先看杯子的外观，"
        let continuation = "拿起杯子就能看见透明刻度。"
        let ending = "接下来我们看看盖子上的标记。"
        let main = opening + continuation + ending
        let answerLead = "关于清洗，" + String(repeating: "用干净的软布擦拭外壁，再把内胆取出来，分开晾干。", count: 3)
        // At the switch, both cards offer the same next sentence.
        let answer = answerLead + continuation + "答疑后面还有自己的说明。"
        let faq = FAQEntry(question: "杯子可以怎样清洗？", keywords: ["清洗"], answer: answer)
        model.upsert(ScriptDocument(title: "双卡", mainText: main + "\n\n另外一段主线原文。", questions: [faq]))
        let screen = UIHostingController(rootView: PrompterView(model: model))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = screen
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let shown = await eventually { self.scroll(in: screen.view, identifier: "livecue.mainCards") != nil }
        XCTAssertTrue(shown)
        let deliver = try XCTUnwrap(model.speech.onTranscript)
        let segment = UUID()
        var spoken = opening
        deliver(spoken, segment)
        let saved = model.progress
        XCTAssertEqual(saved.mainOffset, CueText.normalized(opening).count)
        spoken += "这个要怎么清洗啊"
        deliver(spoken, segment)
        let dual = await eventually {
            let mainView = self.scroll(in: screen.view, identifier: "livecue.mainCards")
            let sideView = self.scroll(in: screen.view, identifier: "livecue.secondaryCards")
            return mainView?.cardViews.first?.card.text == main && sideView?.cardViews.first?.card.text == answer
        }
        XCTAssertTrue(dual)
        let one = try XCTUnwrap(scroll(in: screen.view, identifier: "livecue.mainCards"))
        let two = try XCTUnwrap(scroll(in: screen.view, identifier: "livecue.secondaryCards"))
        let firstFrame = one.convert(one.bounds, to: window), secondFrame = two.convert(two.bounds, to: window)
        XCTAssertGreaterThan(firstFrame.height, 100)
        XCTAssertGreaterThan(secondFrame.height, 100)
        XCTAssertFalse(firstFrame.intersects(secondFrame))
        XCTAssertGreaterThan(firstFrame.height + secondFrame.height, window.bounds.height * 0.6,
                             "Both reading areas together should occupy most of a portrait phone")
        let answerReading = CueText.normalized(answerLead)
            .replacingOccurrences(of: "干净的软布", with: "干净抹布")
            .replacingOccurrences(of: "擦拭外壁", with: "擦试外壁")
        spoken += answerReading
        deliver(spoken, segment)
        let moved = await eventually { two.contentOffset.y > 0 }
        XCTAssertTrue(moved)
        XCTAssertEqual(model.progress, saved)
        XCTAssertEqual(model.secondaryCard?.text, answer)
        spoken += continuation
        deliver(spoken, segment)
        let returned = await eventually { model.secondaryCard == nil && model.progress.mainOffset > saved.mainOffset }
        XCTAssertTrue(returned)
        XCTAssertEqual(model.cards.first?.text, main)
        XCTAssertEqual(model.progress.mainIndex, 0)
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
