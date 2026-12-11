import XCTest
import SwiftUI
import CueCore
@testable import LiveCue

@MainActor
final class SingleCardScreenTests: XCTestCase {
    private let sizePassage = "咱是标准皮鞋尺码，正码正拍，平时皮鞋穿40拍40，鞋带放在旁边。"

    // Use an actual previously supported library shape, including the saved bookmark and FAQs.
    private func restoreDraft(start: Int = 4, sizePassageAt target: Int? = nil) throws -> (AppModel, URL, ScriptDocument) {
        let farIntro = String(repeating: "我们沿着石阶继续上山。", count: 18)
        var paragraphs = ["灯塔旁的旧仓库已经开放。", "把黑色线头放在布样旁。", "那边有一座白色石桥。", "枝头挂着红色灯笼。",
                          "看这里的黑色线头，然后沿着鞋跟寻找蓝色标记。", "打开窗户听听雨声。", "翻开画册，留意画面右上角的金色落款，旁边刻着日期。",
                          "河岸有两排垂柳。", "木盒里也有黑色线头。", farIntro + "举起望远镜观察峡谷深处的银色瀑布，山顶云层看得很清楚。"]
        if let target { paragraphs[target] = sizePassage }
        let faq = FAQEntry(question: "怎样查看样本？", keywords: ["黑色线头"], answer: "打开收纳盒里的小册子。")
        let doc = ScriptDocument(title: "展览", mainText: paragraphs.joined(separator: "\n\n"), questions: [faq])
        struct LibraryV1: Encodable { let version = 1; let documents: [ScriptDocument]; let selectedID: UUID; let progress: [String: CueProgress] }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let saved = LibraryV1(documents: [doc], selectedID: doc.id, progress: [doc.id.uuidString: CueProgress(mainIndex: start, cycle: 3)])
        try JSONEncoder().encode(saved).write(to: directory.appendingPathComponent("library.json"))
        return (AppModel(libraryDirectory: directory), directory, doc)
    }

    func testOneViewportAndFarJumpRequiresConfirmationAtMatchedLine() async throws {
        let (model, directory, doc) = try restoreDraft()
        defer { model.pauseAndSave(); try? FileManager.default.removeItem(at: directory) }
        let window = try ScreenTestSupport.makeWindow(model: model)
        defer { window.isHidden = true }
        await ScreenTestSupport.wait("Main script mounted") { ScreenTestSupport.pane(in: window)?.cardViews.first?.card.text == doc.paragraphs[4] }
        let pane = try XCTUnwrap(ScreenTestSupport.pane(in: window))
        XCTAssertNil(ScreenTestSupport.pane(in: window, identifier: "livecue.secondaryCards"))
        XCTAssertGreaterThan(pane.bounds.height, window.bounds.height * 0.65)
        XCTAssertEqual(model.progress, CueProgress(mainIndex: 4, cycle: 3))
        XCTAssertEqual(model.currentDocument?.questions, doc.questions)
        let deliver = try XCTUnwrap(model.speech.onTranscript), segment = UUID()
        var speech = "看这里的黑色线头"
        deliver(speech, segment)
        XCTAssertEqual(model.progress, CueProgress(mainIndex: 4, mainOffset: speech.count, cycle: 3))
        XCTAssertNil(model.jumpSuggestion)
        speech += "打开窗户听听雨"
        deliver(speech, segment)
        await ScreenTestSupport.wait("Next paragraph moves into reading position") { pane.cardViews.first?.card.text == doc.paragraphs[5] }
        XCTAssertEqual(model.progress.mainIndex, 5)
        let bookmark = model.progress
        let far = "举起望远镜观察峡谷深处的银色瀑布"
        speech += far
        deliver(speech, segment)
        let suggested = try XCTUnwrap(model.jumpSuggestion)
        XCTAssertEqual(suggested.paragraphIndex, 9)
        XCTAssertTrue(doc.paragraphs[9].hasPrefix(suggested.preview)); XCTAssertFalse(suggested.preview.isEmpty)
        XCTAssertEqual(model.progress, bookmark)
        XCTAssertEqual(pane.cardViews.first?.card.text, doc.paragraphs[5])
        let button = try await visibleJumpButton(to: 10, preview: suggested.preview, in: window)
        button.sendActions(for: .touchUpInside)
        await ScreenTestSupport.wait("Confirmed far passage scrolls to the matched TextKit line") {
            guard let card = pane.cardViews.first, card.card.text == doc.paragraphs[9] else { return false }
            let guide = ScreenTestSupport.readingY(pane, card: card, offset: suggested.offset)
            return guide > 0 && abs(pane.contentOffset.y - guide) < 2
        }
        XCTAssertEqual(model.progress, CueProgress(mainIndex: 9, mainOffset: suggested.offset, cycle: 3))
        XCTAssertFalse(model.confirmJump(suggested))
        deliver(speech + "山顶云层", segment)
        XCTAssertEqual(model.progress.mainOffset, suggested.offset + 4)
    }

    private func jumpButton(in view: UIView) -> UIButton? {
        if let button = view as? UIButton, button.accessibilityIdentifier == "livecue.confirmJump" { return button }
        for child in view.subviews {
            if let button = jumpButton(in: child) { return button }
        }
        return nil
    }

    private func visibleJumpButton(to paragraph: Int, preview: String, in window: UIWindow) async throws -> UIButton {
        await ScreenTestSupport.wait("Jump button is visible and receives touches") {
            window.layoutIfNeeded()
            guard let button = self.jumpButton(in: window), button.isEnabled,
                  button.accessibilityLabel == "跳到这里，第 \(paragraph) 段" else { return false }
            let frame = button.convert(button.bounds, to: window)
            guard frame.height >= 44, frame.width >= 44, window.bounds.contains(frame),
                  frame.midY > window.bounds.midY,
                  let hit = window.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil) else { return false }
            return hit === button || hit.isDescendant(of: button)
        }
        let button = try XCTUnwrap(jumpButton(in: window))
        XCTAssertTrue(button.isAccessibilityElement)
        XCTAssertTrue(button.accessibilityTraits.contains(.button))
        XCTAssertEqual(button.configuration?.title, "跳到这里")
        XCTAssertEqual(button.accessibilityValue, preview)
        return button
    }

    func testSizesHeardTwoAndFiveParagraphsAheadWaitForRenderedButton() async throws {
        for (start, target) in [(0, 2), (4, 9)] {
            let (model, directory, doc) = try restoreDraft(start: start, sizePassageAt: target)
            defer { model.pauseAndSave(); try? FileManager.default.removeItem(at: directory) }
            let window = try ScreenTestSupport.makeWindow(model: model)
            defer { window.isHidden = true }
            await ScreenTestSupport.wait("Original paragraph mounted") {
                ScreenTestSupport.pane(in: window)?.cardViews.first?.textView.text == doc.paragraphs[start]
            }
            let pane = try XCTUnwrap(ScreenTestSupport.pane(in: window))
            let viewport = pane.convert(pane.bounds, to: window)
            let bookmark = model.progress
            let deliver = try XCTUnwrap(model.speech.onTranscript), segment = UUID()
            let opening = "我们是标准的皮鞋尺码"
            deliver(opening, segment)
            let button = try await visibleJumpButton(to: target + 1, preview: sizePassage, in: window)
            XCTAssertEqual(model.progress, bookmark)
            XCTAssertEqual(pane.cardViews.first?.textView.text, doc.paragraphs[start])
            let position = button.convert(button.bounds, to: window)
            XCTAssertLessThanOrEqual(viewport.maxY - position.maxY, 24)
            XCTAssertEqual(pane.convert(pane.bounds, to: window), viewport)

            let continuation = "正码正拍，平时皮鞋穿四十拍四十"
            deliver(opening + continuation, segment)
            let latest = try XCTUnwrap(model.jumpSuggestion)
            let expected = CueText.normalized("咱是标准皮鞋尺码，正码正拍，平时皮鞋穿40拍40").count
            XCTAssertEqual(latest.offset, expected)
            let currentButton = try await visibleJumpButton(to: target + 1, preview: sizePassage, in: window)
            XCTAssertTrue(currentButton === button)
            XCTAssertEqual(currentButton.convert(currentButton.bounds, to: window), position)
            XCTAssertEqual(model.progress, bookmark)
            XCTAssertEqual(pane.cardViews.first?.textView.text, doc.paragraphs[start])
            button.sendActions(for: .touchUpInside)
            await ScreenTestSupport.wait("Confirmed target is on screen and prompt disappears") {
                pane.cardViews.first?.textView.text == self.sizePassage && self.jumpButton(in: window) == nil
            }
            XCTAssertEqual(model.progress, CueProgress(mainIndex: target, mainOffset: expected, cycle: 3))
        }
    }

    func testManualDismissalClearsRenderedSuggestion() async throws {
        let (model, directory, doc) = try restoreDraft(start: 0, sizePassageAt: 2)
        defer { model.pauseAndSave(); try? FileManager.default.removeItem(at: directory) }
        let window = try ScreenTestSupport.makeWindow(model: model)
        defer { window.isHidden = true }
        let deliver = try XCTUnwrap(model.speech.onTranscript), id = UUID()
        let opening = "我们是标准的皮鞋尺码"
        deliver(opening, id)
        let obsolete = try await visibleJumpButton(to: 3, preview: sizePassage, in: window)
        let original = "灯塔旁的旧仓库"
        deliver(opening + original, id)
        XCTAssertTrue(self.jumpButton(in: window) === obsolete)
        model.dismissJump(try XCTUnwrap(model.jumpSuggestion))
        await ScreenTestSupport.wait("Manual dismissal clears rendered prompt") { self.jumpButton(in: window) == nil }
        obsolete.sendActions(for: .touchUpInside)
        XCTAssertEqual(model.progress, CueProgress(mainIndex: 0, mainOffset: original.count, cycle: 3))
        XCTAssertEqual(ScreenTestSupport.pane(in: window)?.cardViews.first?.textView.text, doc.paragraphs[0])
    }

    func testFAQAndManualBrowsingFenceCumulativeSpeechAndDismissObsoleteHint() async throws {
        let (model, directory, doc) = try restoreDraft()
        defer { model.pauseAndSave(); try? FileManager.default.removeItem(at: directory) }
        let window = try ScreenTestSupport.makeWindow(model: model)
        defer { window.isHidden = true }
        await ScreenTestSupport.wait("Reader mounted") { ScreenTestSupport.pane(in: window)?.cardViews.first?.card.text == doc.paragraphs[4] }
        let pane = try XCTUnwrap(ScreenTestSupport.pane(in: window))
        let deliver = try XCTUnwrap(model.speech.onTranscript), id = UUID()
        let saved = model.progress, far = "举起望远镜观察峡谷深处的银色瀑布"
        let lookupSegment = UUID(), nearHint = "留意画面右上角的金色落款"
        deliver(nearHint, lookupSegment)
        _ = try await visibleJumpButton(to: 7, preview: doc.paragraphs[6], in: window)
        model.setLookingUpFAQ(true)
        deliver(nearHint + doc.questions[0].answer, lookupSegment)
        await ScreenTestSupport.wait("FAQ lookup removes the rendered prompt") { self.jumpButton(in: window) == nil }
        XCTAssertEqual(model.progress, saved)
        model.setLookingUpFAQ(false)
        deliver(far, id)
        let stale = try XCTUnwrap(model.jumpSuggestion)
        _ = try await visibleJumpButton(to: 10, preview: stale.preview, in: window)
        pane.scrollViewWillBeginDragging(pane)
        pane.setContentOffset(CGPoint(x: 0, y: min(180, pane.contentSize.height - pane.bounds.height)), animated: false)
        pane.scrollViewDidEndDragging(pane, willDecelerate: false)
        pane.layoutIfNeeded()
        let y = pane.contentOffset.y
        let whileBrowsing = far + "留意画面右上角的金色落款"
        deliver(whileBrowsing, id)
        await ScreenTestSupport.wait("Browsing removes the rendered prompt") { self.jumpButton(in: window) == nil }
        XCTAssertNil(model.jumpSuggestion); XCTAssertFalse(model.confirmJump(stale)); XCTAssertEqual(model.progress, saved)
        XCTAssertEqual(pane.contentOffset.y, y, accuracy: 2)
        model.setLookingUpFAQ(true)
        model.setBrowsing(false)
        let duringLookup = whileBrowsing + doc.questions[0].answer + "从头再讲一遍"
        deliver(duringLookup, id)
        model.setLookingUpFAQ(false)
        deliver(duringLookup, id)
        XCTAssertEqual(model.progress, saved)
        XCTAssertEqual(model.currentDocument?.questions.first?.keywords, ["黑色线头"])
        deliver(duringLookup + "看这里的黑色线头", id)
        XCTAssertEqual(model.progress, CueProgress(mainIndex: 4, mainOffset: "看这里的黑色线头".count, cycle: 3))
    }
}
