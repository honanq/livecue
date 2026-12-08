import CueCore
import Foundation
import XCTest
@testable import LiveCue

final class ScriptExportTests: XCTestCase {
    func testSavedFileAndSystemShareCarrySameUTF8() throws {
        let document = ScriptDocument(title: "周五直播.txt", mainText: "欢迎！\r\n\r\n第二段 🧧", questions: [
            FAQEntry(question: "如何清洗？", keywords: ["洗杯子", "清洁"], answer: "只用温水。\n保持干燥。")
        ])
        let file = ScriptTXTExport(document)
        let expected = Data(ScriptParser.export(document).utf8)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let wrapper = file.fileWrapper
        let url = directory.appendingPathComponent(try XCTUnwrap(wrapper.preferredFilename))
        try wrapper.write(to: url, options: .atomic, originalContentsURL: nil)
        XCTAssertEqual(url.lastPathComponent, "周五直播.txt")
        XCTAssertEqual(try Data(contentsOf: url), expected)
        let restored = try TXTImport.read(url)
        XCTAssertEqual(restored.mainText, document.mainText)
        XCTAssertEqual(restored.questions.map(\.question), document.questions.map(\.question))
        XCTAssertEqual(restored.questions.map(\.keywords), document.questions.map(\.keywords))
        XCTAssertEqual(restored.questions.map(\.answer), document.questions.map(\.answer))

        let shared = try SharedScriptFile(file, in: directory)
        XCTAssertTrue(shared.url.isFileURL)
        XCTAssertEqual(shared.url.lastPathComponent, url.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: shared.url), expected)
        let second = try SharedScriptFile(file, in: directory)
        XCTAssertNotEqual(shared.url, second.url)
        shared.remove()
        XCTAssertFalse(FileManager.default.fileExists(atPath: shared.url.deletingLastPathComponent().path))
        XCTAssertEqual(try Data(contentsOf: second.url), expected)
        XCTAssertEqual(try Data(contentsOf: url), expected)
    }

    func testAbandonedShareCleansUpAndInvalidDestinationThrows() throws {
        let file = ScriptTXTExport(ScriptDocument(title: "测试", mainText: "原文"))
        var shared: SharedScriptFile? = try SharedScriptFile(file)
        let url = try XCTUnwrap(shared?.url)
        XCTAssertThrowsError(try SharedScriptFile(file, in: url))
        XCTAssertEqual(try Data(contentsOf: url), Data("原文".utf8))
        shared = nil
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }

    func testSafeReadableFilenames() {
        func filename(_ title: String) -> String {
            ScriptTXTExport(ScriptDocument(title: title, mainText: "原文")).filename
        }
        XCTAssertEqual(filename(" ..春季/活动\\讲稿:\n初版.DOCX "), "春季 活动 讲稿 初版.txt")
        XCTAssertEqual(filename("周五 2.1.TXT.txt"), "周五 2.1.txt")
        XCTAssertEqual(filename("第1.期🧧"), "第1.期🧧.txt")
        XCTAssertEqual(filename(".. /\\\0:.txt"), "我的话术.txt")
        let long = filename(String(repeating: "🧧", count: 160))
        XCTAssertEqual(long, String(repeating: "🧧", count: 50) + ".txt")
    }

    func testFileDocumentRejectsDirectoryAndInvalidUTF8() {
        let invalidFiles = [FileWrapper(directoryWithFileWrappers: [:]),
                            FileWrapper(regularFileWithContents: Data([0xC3, 0x28]))]
        for file in invalidFiles {
            XCTAssertThrowsError(try ScriptTXTExport(file: file)) { error in
                XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain)
                XCTAssertEqual((error as NSError).code, CocoaError.Code.fileReadCorruptFile.rawValue)
            }
        }
    }
}
