import Foundation
import XCTest
import CueCore

final class SingleCardTests: XCTestCase {
    private let lines = [
        "先看铜镜背后的纹饰，然后翻开蓝色画册，最后收起桌上的钥匙。",
        "走到长廊尽头，抬头观察琉璃瓦的颜色，记下日期。",
        "绕过灰色拱门，靠近北侧石刻的凤凰纹样，继续向前。",
        "翻开红色封面的手册，寻找画家留下的签名。",
        "园丁沿着小径修剪矮树，午后再给兰花浇水。",
        "海风吹过白色灯塔，几只海鸥停在木桩旁边。",
        "清晨顺着台阶登上山顶，在云海前合影。",
        "河边的水车缓缓转动，磨坊主人正在装袋。",
        "冬日星空非常清晰，可以看到猎户座的腰带。",
        "打开行李箱，取出橙色丝巾和银色怀表，摆在窗边。"
    ]

    private func make(_ paragraphs: [String]? = nil, progress: CueProgress = CueProgress(),
                      questions: [FAQEntry] = []) -> CueEngine {
        CueEngine(document: ScriptDocument(title: "样稿", mainText: (paragraphs ?? lines).joined(separator: "\n\n"),
                                           questions: questions), progress: progress, singleCard: true)
    }

    private let far = "取出橙色丝巾和银色"
    private let source = "先看铜镜背后的纹饰"

    func testPreviousNextAndNextTwoLocateInsideParagraphs() {
        for (start, target, intro, phrase) in [
            (2, 1, "走到长廊尽头", "抬头观察琉璃瓦的颜色"),
            (0, 1, "走到长廊尽头", "抬头观察琉璃瓦的颜色"),
            (0, 2, "绕过灰色拱门", "靠近北侧石刻的凤凰纹样")
        ] {
            let reader = make(progress: CueProgress(mainIndex: start, cycle: 4))
            reader.ingest(phrase, segmentID: UUID())
            XCTAssertEqual(reader.progress, CueProgress(mainIndex: target, mainOffset: intro.count + phrase.count, cycle: 4))
            XCTAssertNil(reader.jumpSuggestion)
        }
    }

    func testSharedKeywordAndIdenticalOtherParagraphsCannotRelocate() {
        let duplicate = "黑色线头放回透明的玻璃盒中"
        let reader = make([lines[0], duplicate, duplicate, "黑色线头藏在背包里面"])
        let id = UUID()
        for words in ["黑色线头", "黑色线头黑色线头", "黑色线头黑色线头" + duplicate] {
            reader.ingest(words, segmentID: id)
            XCTAssertEqual(reader.progress, CueProgress())
            XCTAssertNil(reader.jumpSuggestion)
        }
    }

    func testCurrentContinuesThroughASRErrorAndCanRewindOnDistinctFreshSpeech() {
        let reader = make(), id = UUID()
        let longer = source + "然后翻开蓝色画册"
        reader.ingest("先看铜镜背面的纹饰然后翻开蓝色画册", segmentID: id)
        XCTAssertEqual(reader.progress.mainOffset, longer.count)
        // This new recognizer heard the earlier phrase again, after a different snapshot.
        reader.ingest("铜镜背后的纹饰", segmentID: UUID())
        XCTAssertEqual(reader.progress, CueProgress(mainOffset: source.count))
    }

    func testDistantProposalTracksLatestOffsetAndConfirmsOnlyOnce() throws {
        let reader = make(), id = UUID()
        reader.ingest(far, segmentID: id)
        let first = try XCTUnwrap(reader.jumpSuggestion)
        XCTAssertEqual(first.paragraphIndex, 9)
        XCTAssertEqual(first.offset, "打开行李箱".count + far.count)
        XCTAssertTrue(first.preview.contains("行李箱"))
        reader.ingest(far + "怀表", segmentID: id)
        let latest = try XCTUnwrap(reader.jumpSuggestion)
        XCTAssertEqual(latest.id, first.id)
        XCTAssertEqual(latest.offset, first.offset + 2)
        XCTAssertEqual(reader.progress, CueProgress())
        XCTAssertTrue(reader.confirmJump(first))
        XCTAssertEqual(reader.progress, CueProgress(mainIndex: 9, mainOffset: latest.offset))
        XCTAssertNil(reader.jumpSuggestion)
        XCTAssertFalse(reader.confirmJump(latest))
    }

    func testConfirmingEndOfLastParagraphShowsThatParagraphUntilNextLapBegins() throws {
        let reader = make(), id = UUID(), last = lines[9]
        reader.ingest(last, segmentID: id)
        let suggestion = try XCTUnwrap(reader.jumpSuggestion)
        XCTAssertTrue(reader.confirmJump(suggestion))
        let end = CueProgress(mainIndex: 9, mainOffset: CueText.normalized(last).count)
        XCTAssertEqual(reader.progress, end)
        reader.ingest(last + "随口聊聊", segmentID: id)
        XCTAssertEqual(reader.progress, end)
        reader.ingest(last + "随口聊聊" + source, segmentID: id)
        XCTAssertEqual(reader.progress, CueProgress(mainOffset: source.count, cycle: 2))
    }

    func testLateTapCannotConsumeReplacementOrNewGenerationForSameTarget() throws {
        let reader = make(), id = UUID(), other = "河边的水车缓缓转动"
        reader.ingest(far, segmentID: id)
        let first = try XCTUnwrap(reader.jumpSuggestion)
        reader.ingest(far + other, segmentID: id)
        let replacement = try XCTUnwrap(reader.jumpSuggestion)
        XCTAssertEqual(replacement.paragraphIndex, 7)
        XCTAssertNotEqual(replacement.id, first.id)
        XCTAssertFalse(reader.confirmJump(first))
        reader.dismissJump()
        reader.ingest(far + other, segmentID: id)
        XCTAssertNil(reader.jumpSuggestion)
        reader.ingest(far + other + far, segmentID: id)
        let again = try XCTUnwrap(reader.jumpSuggestion)
        XCTAssertNotEqual(again.id, first.id)
        XCTAssertFalse(reader.confirmJump(first))
        XCTAssertFalse(reader.confirmJump(replacement))
        XCTAssertTrue(reader.confirmJump(again))
    }

    func testReturningToSourceInvalidatesProposalThroughRollbackAndReplay() throws {
        let reader = make(), id = UUID()
        reader.ingest(far, segmentID: id)
        let old = try XCTUnwrap(reader.jumpSuggestion)
        reader.ingest(far + source, segmentID: id)
        reader.ingest(far, segmentID: id)
        reader.ingest(far + source, segmentID: id)
        XCTAssertEqual(reader.progress, CueProgress(mainOffset: source.count))
        XCTAssertNil(reader.jumpSuggestion)
        XCTAssertFalse(reader.confirmJump(old))
    }

    func testOffScriptAndAmbiguousFreshSpeechInvalidatePendingJump() throws {
        for contrary in ["天气怎么样门口还有客人吗", "重复段落中的相同句子"] {
            let reader = make(lines + ["重复段落中的相同句子", "重复段落中的相同句子"]), id = UUID()
            reader.ingest(far, segmentID: id)
            let old = try XCTUnwrap(reader.jumpSuggestion)
            reader.ingest(far + contrary, segmentID: id)
            XCTAssertNil(reader.jumpSuggestion)
            XCTAssertFalse(reader.confirmJump(old))
            XCTAssertEqual(reader.progress, CueProgress())
        }
    }

    func testManualSeekFencesSuggestionAndCumulativeEvidence() throws {
        let reader = make(), id = UUID()
        reader.ingest(far, segmentID: id)
        let old = try XCTUnwrap(reader.jumpSuggestion)
        let card = reader.mainBrowseCards()[4]
        XCTAssertTrue(reader.seekMainParagraph(at: 4, cardID: card.id, offset: 3))
        reader.ingest(String(far.prefix(4)), segmentID: id)
        reader.ingest(far, segmentID: id)
        XCTAssertFalse(reader.confirmJump(old))
        XCTAssertNil(reader.jumpSuggestion)
        XCTAssertEqual(reader.progress, CueProgress(mainIndex: 4, mainOffset: 3))
    }

    func testAliasesQuestionsAndAnswerTextNeverOpenASideCard() {
        let faq = FAQEntry(question: "丝巾如何领取", keywords: [source, "丝巾如何领取"], answer: "请先向服务台出示门票")
        let reader = make(questions: [faq])
        reader.ingest(source, segmentID: UUID())
        XCTAssertEqual(reader.progress.mainOffset, source.count)
        reader.ingest("请问丝巾如何领取？" + faq.answer, segmentID: UUID())
        XCTAssertEqual(reader.progress.mainOffset, source.count)
        XCTAssertNil(reader.displayedSecondaryCard)
        XCTAssertNil(reader.jumpSuggestion)
        XCTAssertNil(reader.notice)
    }

    func testSuspensionRetiresSegmentsFencesRestartsAndStillAllowsNavigation() throws {
        let reader = make(), oldID = UUID(), id = UUID()
        reader.ingest(far, segmentID: oldID)
        let stale = try XCTUnwrap(reader.jumpSuggestion)
        reader.setMatchingSuspended(true)
        reader.next()
        let paused = "从头再讲一遍" + far
        reader.ingest(paused, segmentID: id)
        XCTAssertFalse(reader.confirmJump(stale))
        XCTAssertNil(reader.jumpSuggestion)
        XCTAssertEqual(reader.progress, CueProgress(mainIndex: 1))
        reader.setMatchingSuspended(false)
        reader.ingest(paused, segmentID: id)
        reader.ingest(far + source, segmentID: oldID)
        reader.ingest(String(paused.prefix(3)), segmentID: id)
        reader.ingest(paused, segmentID: id)
        XCTAssertEqual(reader.progress, CueProgress(mainIndex: 1))
        XCTAssertNil(reader.jumpSuggestion)
        let fresh = "走到长廊尽头"
        reader.ingest(paused + fresh, segmentID: id)
        XCTAssertEqual(reader.progress, CueProgress(mainIndex: 1, mainOffset: fresh.count))
    }

    func testRestartWordPartiallyHeardWhilePausedStaysFenced() {
        let reader = make(progress: CueProgress(mainIndex: 3)), id = UUID()
        reader.setMatchingSuspended(true)
        reader.ingest("从头再讲", segmentID: id)
        reader.setMatchingSuspended(false)
        reader.ingest("从头再讲一遍", segmentID: id)
        XCTAssertEqual(reader.progress, CueProgress(mainIndex: 3))
        reader.ingest("从头再讲一遍从头再讲一遍", segmentID: id)
        XCTAssertEqual(reader.progress, CueProgress())
    }

    func testWholeShortLocalParagraphRequiresUniqueSourceText() {
        let rare = "琉璃缠枝纹"
        let reader = make([lines[0], rare, lines[2]])
        reader.ingest(rare, segmentID: UUID())
        XCTAssertEqual(reader.progress, CueProgress(mainIndex: 2)) // finished the short second paragraph
        let repeated = make([lines[0], "黑色线头", "盒中藏着黑色线头等待清理"])
        repeated.ingest("黑色线头", segmentID: UUID())
        XCTAssertEqual(repeated.progress, CueProgress())
        XCTAssertNil(repeated.jumpSuggestion)
    }

    func testGlobalAndNearbySpeechInOnePacketLeaveTheLatestRouteActive() throws {
        let near = "抬头观察琉璃瓦的颜色"
        let localPosition = CueProgress(mainIndex: 1, mainOffset: "走到长廊尽头".count + near.count)
        let first = make()
        first.ingest(near + far, segmentID: UUID())
        XCTAssertEqual(first.progress, localPosition)
        XCTAssertEqual(try XCTUnwrap(first.jumpSuggestion).paragraphIndex, 9)
        let second = make()
        second.ingest(far + near, segmentID: UUID())
        XCTAssertEqual(second.progress, localPosition)
        XCTAssertNil(second.jumpSuggestion)
    }

    func testRenewalRequiresFreshEvidenceAndInvalidatesThePreviousButton() throws {
        let reader = make(), firstID = UUID(), secondID = UUID()
        reader.ingest(far, segmentID: firstID)
        let old = try XCTUnwrap(reader.jumpSuggestion)
        reader.ingest("怀表", segmentID: secondID)
        let next = try XCTUnwrap(reader.jumpSuggestion)
        XCTAssertEqual(next.offset, old.offset + 2)
        XCTAssertNotEqual(next.id, old.id)
        reader.ingest(far + source, segmentID: firstID)
        XCTAssertFalse(reader.confirmJump(old))
        XCTAssertTrue(reader.confirmJump(next))
    }

    func testCurrentOccurrenceWinsOnRepeatedWordsAndDistinctEarlierPhraseCanWinBack() {
        let opening = "左侧围墙挂着一盏青铜油灯"
        let middle = "黑色线头藏在木箱里"
        let later = "走向大厅角落再揭开布袋"
        let source = opening + middle + later + middle + "最后关好门窗"
        let start = opening.count + middle.count + later.count
        let reader = make([source], progress: CueProgress(mainOffset: start))
        reader.ingest(middle, segmentID: UUID())
        XCTAssertEqual(reader.progress.mainOffset, start + middle.count)
        reader.ingest("围墙挂着一盏青铜油灯", segmentID: UUID())
        XCTAssertEqual(reader.progress.mainOffset, opening.count)
    }

    func testSingleParagraphWrapAndPriorRestartDoNotReplay() {
        let text = "最后感谢各位朋友的陪伴"
        let reader = make([text]), id = UUID()
        let command = "从头再讲一遍"
        reader.ingest(command, segmentID: id)
        reader.ingest(command + text + text, segmentID: id)
        XCTAssertEqual(reader.progress, CueProgress(cycle: 2))
        reader.ingest(command + text, segmentID: id)
        reader.ingest(command + text + text, segmentID: id)
        reader.ingest(command + text + text + "嗯", segmentID: id)
        XCTAssertEqual(reader.progress, CueProgress(cycle: 2))
        reader.ingest(command + text + text + "嗯" + command, segmentID: id)
        XCTAssertEqual(reader.progress, CueProgress())
    }
}
