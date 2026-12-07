import Foundation
import XCTest
@testable import CueCore

final class ScriptParserTests: XCTestCase {
    func testPlainTextAndTitleAreNotRewritten() throws {
        let raw = "  Café，ＡＢＣ！  \r\n第二行\r\n\r\n  下一段。\t\r\n"
        let document = try ScriptParser.parse(raw, title: "未朗读的标题")
        XCTAssertEqual(document.mainText, raw)
        XCTAssertEqual(document.paragraphs, ["  Café，ＡＢＣ！  \r\n第二行", "  下一段。\t"])
        XCTAssertEqual(document.title, "未朗读的标题")
        XCTAssertTrue(document.questions.isEmpty)
    }

    func testNormalizationIsMatchingOnly() {
        let raw = " ＣＡＦÉ，123！你好\n世界 👋 "
        XCTAssertEqual(CueText.normalized(raw), "cafe123你好世界")
        let engine = CueEngine(document: ScriptDocument(title: "标题", mainText: raw))
        XCTAssertEqual(engine.cards(count: 3)[0].text, raw)
    }

    func testParagraphsPreserveInternalNewlinesAndIgnoreBlankSeparators() {
        let raw = "\n\n第一行\n  第二行  \n \t\n第三行\n\n"
        XCTAssertEqual(ScriptDocument(title: "", mainText: raw).paragraphs,
                       ["第一行\n  第二行  ", "第三行"])
    }

    func testStructuredMultilineCRLFPreservesSpokenPayload() throws {
        let text = "[主线]\r\n  主线，原文！\r\n\r\n[问答]\r\nQ: 运费多少？\r\nK: 运费, 邮费，配送\r\nA:  全国包邮。  \r\n第二行不改写！"
        let result = try ScriptParser.parse(text, title: "标题")
        XCTAssertEqual(result.mainText, "  主线，原文！\r\n")
        XCTAssertEqual(result.paragraphs, ["  主线，原文！"])
        XCTAssertEqual(result.questions.count, 1)
        XCTAssertEqual(result.questions[0].question, " 运费多少？")
        XCTAssertEqual(result.questions[0].keywords, ["运费", "邮费", "配送"])
        XCTAssertEqual(result.questions[0].answer, "  全国包邮。  \r\n第二行不改写！")
    }

    func testMultilineAnswerAndNextQuestion() throws {
        let result = try ScriptParser.parse("[主线]\n主线\n[问答]\nQ:一问\nA:一答\n续答\nQ:二问\nA:二答", title: "")
        XCTAssertEqual(result.questions.map(\.answer), ["一答\n续答", "二答"])
    }

    func testImportedAndStoredChineseAliasesResolveIndividually() throws {
        let aliases = "清洗、清洁；洗杯子"
        let doc = try ScriptParser.parse("[主线]\n正文\n[问答]\nQ:怎样清理？\nK:" + aliases + "\nA:答，照原样。", title: "练习")
        let old = FAQEntry(question: "怎样清理？", keywords: [aliases], answer: "答，照原样。")
        XCTAssertEqual(doc.questions.first?.searchKeywords, ["清洗", "清洁", "洗杯子"])
        XCTAssertEqual(old.searchKeywords, doc.questions.first?.searchKeywords)
        XCTAssertEqual(doc.questions.first?.answer, old.answer)
    }

    func testMainOnlyStructuredDocument() throws {
        let result = try ScriptParser.parse("[主线]\n第一段\n\n第二段\n", title: "")
        XCTAssertEqual(result.mainText, "第一段\n\n第二段\n")
        XCTAssertTrue(result.questions.isEmpty)
    }

    func testNonStandaloneMarkersArePlainText() throws {
        let text = "这句话包含 [主线] 和 [问答]，不是结构标记。\nQ: 也是原文"
        XCTAssertEqual(try ScriptParser.parse(text, title: "").mainText, text)
    }

    func testInvalidStructuredInputsThrowInsteadOfLosingData() {
        let invalid = [
            "", " \n\t", "！！！", "[问答]\nQ:问题\nA:答案",
            "前言会丢失\n[主线]\n正文", "[主线]\n[问答]\nQ:问题\nA:答案",
            "[主线]\n正文\n[主线]\n更多", "[主线]\n正文\n[问答]",
            "[主线]\n正文\n[问答]\nQ:问题", "[主线]\n正文\n[问答]\nA:答案",
            "[主线]\n正文\n[问答]\nQ:\nA:答案",
            "[主线]\n正文\n[问答]\nQ:问题\nA:  ",
            "[主线]\n正文\n[问答]\n无法识别的说明",
            "[主线]\n正文\n[问答]\nQ:问题\n这不是答案前缀",
            "[主线]\n正文\n[问答]\nQ:问题\nA:答案\nA:重复",
            "[主线]\n正文\n[问答]\nQ:问题\nA:答案\nK:晚到",
            "[主线]\n正文\n[问答]\nQ:问题\nK:甲\nK:乙\nA:答案",
            "[主线]\n正文\n[问答]\nQ:问题\nA:答案\n[问答]"
        ]
        for text in invalid {
            XCTAssertThrowsError(try ScriptParser.parse(text, title: ""), text) { error in
                XCTAssertNotNil(error as? ScriptParseError)
                XCTAssertFalse(error.localizedDescription.isEmpty)
            }
        }
    }

    func testDocumentAndProgressCodableRoundTrip() throws {
        let document = ScriptDocument(title: "稿件", mainText: "原文", questions: [
            FAQEntry(question: "问题", keywords: ["关键词"], answer: "答案\r\n第二行")
        ])
        XCTAssertEqual(try JSONDecoder().decode(ScriptDocument.self, from: JSONEncoder().encode(document)), document)
        let progress = CueProgress(mainIndex: 3, mainOffset: 17, cycle: 4)
        XCTAssertEqual(try JSONDecoder().decode(CueProgress.self, from: JSONEncoder().encode(progress)), progress)
    }
}
