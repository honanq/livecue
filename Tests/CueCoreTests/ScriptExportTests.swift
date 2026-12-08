import Foundation
import XCTest
@testable import CueCore

final class ScriptExportTests: XCTestCase {
    // Swift String equality allows canonical equivalence. Compare the actual UTF-8 for export.
    @discardableResult
    private func roundTrip(_ source: ScriptDocument, file: StaticString = #filePath, line: UInt = #line) throws -> String {
        let text = ScriptParser.export(source)
        let imported = try ScriptParser.parse(text, title: "新文件名")
        XCTAssertEqual(imported.title, "新文件名", file: file, line: line)
        XCTAssertEqual(Data(source.mainText.utf8), Data(imported.mainText.utf8), file: file, line: line)
        XCTAssertEqual(source.questions.count, imported.questions.count, file: file, line: line)
        for (original, restored) in zip(source.questions, imported.questions) {
            XCTAssertEqual(Data(original.question.utf8), Data(restored.question.utf8), file: file, line: line)
            XCTAssertEqual(original.keywords.map { Data($0.utf8) }, restored.keywords.map { Data($0.utf8) }, file: file, line: line)
            XCTAssertEqual(Data(original.answer.utf8), Data(restored.answer.utf8), file: file, line: line)
            XCTAssertEqual(original.searchKeywords, restored.searchKeywords, file: file, line: line)
            XCTAssertFalse(text.contains(original.id.uuidString), file: file, line: line)
        }
        XCTAssertFalse(text.contains(source.id.uuidString), file: file, line: line)
        return text
    }

    func testMainOnlyExportsRawUTF8() throws {
        let main = "  Cafe\u{301}・第００３节 👩🏽‍💻\r\nQ:原话\\n\n\r\n\n"
        let text = try roundTrip(ScriptDocument(title: "标题在文件名中", mainText: main))
        XCTAssertEqual(Data(text.utf8), Data(main.utf8))
    }

    func testTemplateKeepsSpacesKeywordsAndAnswerBoundaries() throws {
        let doc = ScriptDocument(title: "", mainText: "  第01段。\n\n", questions: [
            FAQEntry(question: "  第一题？  ", keywords: ["简称", "别名"], answer: "  A:原话\r\n第二行  \n\n"),
            FAQEntry(question: "Q:第二题", answer: "\t收尾！\n")
        ])
        let expected = "[主线]\n  第01段。\n\n\n[问答]\nQ:  第一题？  \nK:简称,别名\nA:  A:原话\r\n第二行  \n\n\nQ:Q:第二题\nA:\t收尾！\n"
        XCTAssertEqual(try roundTrip(doc), expected)
    }

    func testCarriageReturnAtStructuralBoundaries() throws {
        let doc = ScriptDocument(title: "", mainText: "首行\n\r", questions: [
            FAQEntry(question: "第一题", answer: "答案\r\n第二行\r"),
            FAQEntry(question: "第二题", answer: "末行\r\n\r\n")
        ])
        XCTAssertTrue(try roundTrip(doc).hasPrefix("[主线]"))
    }

    func testLiteralMarkersBackslashesAndMultilineEditorFields() throws {
        let markerLines = "[主线]\r\n[问答]\nQ:原句\rK:原句\nA:原句\n\\n\\\"\\\\\n[LiveCue TXT 1]"
        let doc = ScriptDocument(title: "", mainText: markerLines + "\r\n", questions: [
            FAQEntry(question: " \t前缀？\r\n" + markerLines + "\r", answer: " \t" + markerLines + "\n\n"),
            FAQEntry(question: "\u{301}Q:第二个", answer: "\u{301}A:保留组合字符\r")
        ])
        let text = try roundTrip(doc)
        XCTAssertTrue(text.hasPrefix("[LiveCue TXT 1]\n[主线]\n"))
        XCTAssertTrue(text.contains("Q:"))
        XCTAssertTrue(text.contains("[问答]"))
        _ = try roundTrip(ScriptDocument(title: "", mainText: text))
    }

    func testLegacyKeywordGroupsEmptyEntriesAndPunctuationSurvive() throws {
        let doc = ScriptDocument(title: "", mainText: "！", questions: [
            FAQEntry(question: "", keywords: [" 甲、乙；丙 ", "", "！", "跨\r\n行"], answer: "。"),
            FAQEntry(question: "？", answer: ""),
            FAQEntry(question: "", answer: "")
        ])
        _ = try roundTrip(doc)
        for main in ["", "\n\t", "。"] {
            _ = try roundTrip(ScriptDocument(title: "", mainText: main))
        }
    }

    func testApparentlyValidTemplateCannotCreateAnExtraFAQOrSplitStoredAliases() throws {
        for entry in [FAQEntry(question: "首问", answer: "首答\nQ:引用的问题\nA:引用的答案"),
                      FAQEntry(question: "一问", keywords: ["甲、乙；丙"], answer: "一答")] {
            let text = try roundTrip(ScriptDocument(title: "", mainText: "正文", questions: [entry]))
            XCTAssertTrue(text.hasPrefix("[LiveCue TXT 1]\n"))
        }
    }

    func testFileDecoderCanKeepLiteralBOMAndNUL() throws {
        for main in ["\u{feff}开头", "正文\0末尾"] {
            let text = try roundTrip(ScriptDocument(title: "", mainText: main))
            XCTAssertFalse(text.utf8.starts(with: [0xEF, 0xBB, 0xBF]))
            XCTAssertFalse(text.utf8.contains(0))
        }
    }

    func testLegacyHeaderAndEscapesRemainLiteralAndMalformedFieldsThrow() throws {
        let plain = "[LiveCue TXT 1]\n\\n 文字"
        XCTAssertEqual(try roundTrip(ScriptDocument(title: "", mainText: plain)), plain)
        let template = "[主线]\n[LiveCue TXT 1]\n[问答]\nQ:\"literal\"\nA:\\r\\n"
        let parsed = try ScriptParser.parse(template, title: "")
        XCTAssertEqual(try roundTrip(parsed), template)
        XCTAssertThrowsError(try ScriptParser.parse("[LiveCue TXT 1]\n[主线]\n\"unterminated", title: ""))
        XCTAssertThrowsError(try ScriptParser.parse("[主线]\n正文\n[问答]\nQ:\nA:", title: ""))
    }
}
