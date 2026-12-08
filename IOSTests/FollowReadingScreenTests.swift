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
        let sidePosition = model.secondaryOffset
        spoken += continuation
        deliver(spoken, segment)
        let returned = await eventually { !model.isReadingSecondary && model.progress.mainOffset > saved.mainOffset }
        XCTAssertTrue(returned)
        XCTAssertEqual(model.secondaryCard?.text, answer)
        XCTAssertEqual(model.secondaryOffset, sidePosition)
        XCTAssertTrue(scroll(in: screen.view, identifier: "livecue.secondaryCards") === two)
        XCTAssertEqual(model.cards.first?.text, main)
        XCTAssertEqual(model.progress.mainIndex, 0)
    }

    func testReturnToEarlierSpokenLineParksSecondPaneUntilDifferentPassageIsSpoken() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = AppModel(libraryDirectory: directory)
        defer {
            model.pauseAndSave()
            try? FileManager.default.removeItem(at: directory)
        }
        let lead = String(repeating: "走进展厅可以看到左侧的橱窗。", count: 8)
        let anchor = "青铜镜背刻着一只展翅的白鹤。"
        let bridge = String(repeating: "继续往前走就能看到展厅的出口。", count: 8)
        let main = lead + anchor + bridge + "出口处摆着下一场展览的宣传册。"
        let other = String(repeating: "夜空中的星星各有自己的运行轨道。", count: 10)
        let otherAnchor = "银河中央有一颗特别明亮的蓝色巨星。"
        let sidePassage = other + otherAnchor + "旁边是红色的星云。"
        let faq = FAQEntry(question: "纪念邮戳在哪里盖？", keywords: ["邮戳"],
                           answer: String(repeating: "领取时先出示票根，再把明信片放到工作人员面前。", count: 7))
        let newLead = String(repeating: "把透镜放在支架上观察清晰的图像。", count: 8)
        let newAnchor = "调整焦距直到木纹的边缘变得清晰。"
        let nextLines = "先看棱镜右侧的蓝色刻线，再看玻璃底座上的银色编号，最后沿着外圈旋紧旋钮。"
        let optical = newLead + newAnchor + nextLines + "记录此时的刻度。"
        model.upsert(ScriptDocument(title: "展览", mainText: [main, sidePassage, optical].joined(separator: "\n\n"), questions: [faq]))
        let screen = UIHostingController(rootView: PrompterView(model: model))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = screen
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let mounted = await eventually { self.scroll(in: screen.view, identifier: "livecue.mainCards") != nil }
        XCTAssertTrue(mounted)
        let first = try XCTUnwrap(scroll(in: screen.view, identifier: "livecue.mainCards"))
        let emptyStateMainFrame = first.convert(first.bounds, to: window)
        XCTAssertLessThan(emptyStateMainFrame.height, window.bounds.height * 0.55)
        let deliver = try XCTUnwrap(model.speech.onTranscript)
        let segment = UUID()
        let before = CueText.normalized(lead + anchor + bridge)
        for length in stride(from: 32, to: before.count, by: 32) { deliver(String(before.prefix(length)), segment) }
        deliver(before, segment)
        XCTAssertEqual(model.progress.mainOffset, before.count)
        var transcript = before + faq.question
        deliver(transcript, segment)
        let sideShown = await eventually { self.scroll(in: screen.view, identifier: "livecue.secondaryCards")?.cardViews.first?.card.text == faq.answer }
        XCTAssertTrue(sideShown)
        let side = try XCTUnwrap(scroll(in: screen.view, identifier: "livecue.secondaryCards"))
        transcript += String(CueText.normalized(faq.answer).prefix(68))
        deliver(transcript, segment)
        func lineY(_ pane: ReadingCardsScrollView, _ offset: Int) -> CGFloat {
            guard let card = pane.cardViews.first else { return -1 }
            let line = card.readingLineRect(normalizedOffset: offset)
            return min(max(0, pane.contentSize.height - pane.bounds.height), max(0, card.frame.minY + line.minY - pane.bounds.height / 3))
        }
        let scrolled = await eventually { model.secondaryOffset > 0 && side.contentOffset.y > 0 && abs(side.contentOffset.y - lineY(side, model.secondaryOffset)) < 2 }
        XCTAssertTrue(scrolled)
        let sideY = side.contentOffset.y
        let sideOffset = model.secondaryOffset
        let beforeFrame = first.convert(first.bounds, to: window)
        XCTAssertEqual(beforeFrame.minY, emptyStateMainFrame.minY, accuracy: 1)
        XCTAssertEqual(beforeFrame.height, emptyStateMainFrame.height, accuracy: 1)
        first.scrollViewWillBeginDragging(first)
        first.setContentOffset(.zero, animated: false)
        let paused = await eventually { first.isFollowPaused }
        XCTAssertTrue(paused)

        transcript += anchor
        deliver(transcript, segment)
        let backAt = CueText.normalized(lead + anchor).count
        let located = await eventually {
            !model.isReadingSecondary && model.progress.mainOffset == backAt &&
                !first.isFollowPaused && abs(first.contentOffset.y - lineY(first, backAt)) < 2
        }
        XCTAssertTrue(located, "Returning by voice must move the main viewport to the spoken earlier line")
        XCTAssertGreaterThan(first.contentOffset.y, 0)
        XCTAssertEqual(model.secondaryOffset, sideOffset)
        XCTAssertEqual(side.contentOffset.y, sideY, accuracy: 1)
        let afterFrame = first.convert(first.bounds, to: window)
        XCTAssertEqual(afterFrame.minY, beforeFrame.minY, accuracy: 1)
        XCTAssertEqual(afterFrame.height, beforeFrame.height, accuracy: 1)
        XCTAssertTrue(scroll(in: screen.view, identifier: "livecue.secondaryCards") === side)
        transcript += String(CueText.normalized(bridge).prefix(12))
        deliver(transcript, segment)
        XCTAssertEqual(model.progress.mainOffset, backAt + 12)
        XCTAssertEqual(model.secondaryCard?.text, faq.answer)
        XCTAssertEqual(side.contentOffset.y, sideY, accuracy: 1)

        transcript += otherAnchor
        deliver(transcript, segment)
        let newOffset = CueText.normalized(other + otherAnchor).count
        let replaced = await eventually {
            guard let pane = self.scroll(in: screen.view, identifier: "livecue.secondaryCards"),
                  pane.cardViews.first?.card.text == sidePassage else { return false }
            return model.isReadingSecondary && model.secondaryOffset == newOffset &&
                abs(pane.contentOffset.y - lineY(pane, newOffset)) < 2
        }
        XCTAssertTrue(replaced, "A different passage should open at the line that was actually spoken")

        // Leave the unfinished astronomy passage straight for the middle of the optics passage.
        let parkedMain = model.progress
        let mainY = first.contentOffset.y
        transcript += newAnchor
        deliver(transcript, segment)
        let opticalOffset = CueText.normalized(newLead + newAnchor).count
        let switchedDirectly = await eventually {
            guard let pane = self.scroll(in: screen.view, identifier: "livecue.secondaryCards"),
                  pane.cardViews.first?.card.text == optical else { return false }
            return model.isReadingSecondary && model.secondaryOffset == opticalOffset && pane.contentOffset.y > 0 &&
                abs(pane.contentOffset.y - lineY(pane, opticalOffset)) < 2
        }
        XCTAssertTrue(switchedDirectly, "The new spoken passage must replace the active second card at its matching line")
        let opticsPane = try XCTUnwrap(scroll(in: screen.view, identifier: "livecue.secondaryCards"))
        let initialY = opticsPane.contentOffset.y
        transcript += nextLines
        deliver(transcript, segment)
        let continuedOffset = opticalOffset + CueText.normalized(nextLines).count
        let followed = await eventually {
            model.secondaryOffset == continuedOffset && opticsPane.contentOffset.y > initialY &&
                abs(opticsPane.contentOffset.y - lineY(opticsPane, continuedOffset)) < 2
        }
        XCTAssertTrue(followed, "Subsequent partials must scroll the replacement passage")
        XCTAssertEqual(model.progress, parkedMain)
        XCTAssertEqual(first.contentOffset.y, mainY, accuracy: 1)
    }

    func testExportedKeywordsReimportAndInterruptAMatchingMainSentence() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = AppModel(libraryDirectory: directory)
        defer {
            model.pauseAndSave()
            try? FileManager.default.removeItem(at: directory)
        }
        let lead = "我们先看看这块布样。"
        let keyword = "黑色线头"
        let nextWords = "翻到背面再看蓝色编号"
        let main = lead + keyword + "，" + nextWords + "，接着讲另外一个样本。"
        let entry = FAQEntry(question: "布样细节", keywords: ["示范记号", keyword], answer: "  对照样本 A-03。\n第二行照原样展示。")
        let doc = ScriptDocument(title: "布样演练", mainText: main, questions: [entry])
        let file = directory.appendingPathComponent("布样演练.txt")
        try Data(ScriptParser.export(doc).utf8).write(to: file)
        let imported = try TXTImport.read(file)
        XCTAssertEqual(imported.mainText, main)
        XCTAssertEqual(imported.questions.first?.searchKeywords, entry.searchKeywords)
        XCTAssertEqual(imported.questions.first?.answer, entry.answer)
        model.upsert(imported)

        let screen = UIHostingController(rootView: PrompterView(model: model))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = screen
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        let deliver = try XCTUnwrap(model.speech.onTranscript)
        let segment = UUID()
        deliver(lead, segment)
        XCTAssertFalse(model.isReadingSecondary)
        for partial in ["黑", "黑色", "黑色线", keyword] { deliver(lead + partial, segment) }
        let showed = await eventually {
            model.isReadingSecondary && self.scroll(in: screen.view, identifier: "livecue.secondaryCards")?.cardViews.first?.textView.textStorage.string == entry.answer
        }
        XCTAssertTrue(showed, "A configured keyword alone must open its saved answer even when it is also the next main phrase")
        XCTAssertEqual(model.secondaryOffset, 0)
        deliver(lead + keyword + "。", segment)
        XCTAssertTrue(model.isReadingSecondary, "A punctuation-only revision is not a return to the main script")
        deliver(lead + keyword + nextWords, segment)
        let returned = await eventually {
            !model.isReadingSecondary && model.cards.first?.text == main &&
                model.progress.mainOffset == CueText.normalized(lead + keyword + nextWords).count
        }
        XCTAssertTrue(returned, "New main text after the keyword must take the reader back to the actual spoken line")
        XCTAssertEqual(model.secondaryCard?.text, entry.answer)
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
