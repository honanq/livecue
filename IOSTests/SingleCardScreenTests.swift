import XCTest
import SwiftUI
import CueCore
@testable import LiveCue

@MainActor
final class SingleCardScreenTests: XCTestCase {
    // Use an actual previously supported library shape, including the saved bookmark and FAQs.
    private func restoreDraft() throws -> (AppModel, URL, ScriptDocument) {
        let farIntro = String(repeating: "我们沿着石阶继续上山。", count: 18)
        let paragraphs = ["灯塔旁的旧仓库已经开放。", "把黑色线头放在布样旁。", "那边有一座白色石桥。", "枝头挂着红色灯笼。",
                          "看这里的黑色线头，然后沿着鞋跟寻找蓝色标记。", "打开窗户听听雨声。", "翻开画册，留意画面右上角的金色落款，旁边刻着日期。",
                          "河岸有两排垂柳。", "木盒里也有黑色线头。", farIntro + "举起望远镜观察峡谷深处的银色瀑布，山顶云层看得很清楚。"]
        let faq = FAQEntry(question: "怎样查看样本？", keywords: ["黑色线头"], answer: "打开收纳盒里的小册子。")
        let doc = ScriptDocument(title: "展览", mainText: paragraphs.joined(separator: "\n\n"), questions: [faq])
        struct LibraryV1: Encodable { let version = 1; let documents: [ScriptDocument]; let selectedID: UUID; let progress: [String: CueProgress] }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let saved = LibraryV1(documents: [doc], selectedID: doc.id, progress: [doc.id.uuidString: CueProgress(mainIndex: 4, cycle: 3)])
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
        speech += "留意画面右上角的金色落款"
        deliver(speech, segment)
        await ScreenTestSupport.wait("Nearby paragraph moves into reading position") { pane.cardViews.first?.card.text == doc.paragraphs[6] }
        XCTAssertEqual(model.progress.mainIndex, 6)
        let bookmark = model.progress
        let far = "举起望远镜观察峡谷深处的银色瀑布"
        speech += far
        deliver(speech, segment)
        let suggested = try XCTUnwrap(model.jumpSuggestion)
        XCTAssertEqual(suggested.paragraphIndex, 9)
        XCTAssertTrue(doc.paragraphs[9].hasPrefix(suggested.preview)); XCTAssertFalse(suggested.preview.isEmpty)
        XCTAssertEqual(model.progress, bookmark)
        XCTAssertEqual(pane.cardViews.first?.card.text, doc.paragraphs[6])
        XCTAssertTrue(model.confirmJump(suggested))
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

    func testFAQAndManualBrowsingFenceCumulativeSpeechAndDismissObsoleteHint() async throws {
        let (model, directory, doc) = try restoreDraft()
        defer { model.pauseAndSave(); try? FileManager.default.removeItem(at: directory) }
        let window = try ScreenTestSupport.makeWindow(model: model)
        defer { window.isHidden = true }
        await ScreenTestSupport.wait("Reader mounted") { ScreenTestSupport.pane(in: window)?.cardViews.first?.card.text == doc.paragraphs[4] }
        let pane = try XCTUnwrap(ScreenTestSupport.pane(in: window))
        let deliver = try XCTUnwrap(model.speech.onTranscript), id = UUID()
        let saved = model.progress, far = "举起望远镜观察峡谷深处的银色瀑布"
        deliver(far, id)
        let stale = try XCTUnwrap(model.jumpSuggestion)
        pane.scrollViewWillBeginDragging(pane)
        pane.setContentOffset(CGPoint(x: 0, y: min(180, pane.contentSize.height - pane.bounds.height)), animated: false)
        pane.scrollViewDidEndDragging(pane, willDecelerate: false)
        let y = pane.contentOffset.y
        let whileBrowsing = far + "留意画面右上角的金色落款"
        deliver(whileBrowsing, id)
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
