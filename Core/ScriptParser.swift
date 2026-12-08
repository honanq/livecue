import Foundation

public enum ScriptParseError: Error, Equatable, LocalizedError {
    case invalid(line: Int, reason: String)

    public var errorDescription: String? {
        switch self {
        case let .invalid(line, reason): return "第 \(line) 行：\(reason)"
        }
    }
}

public enum ScriptParser {
    // This header followed by [主线] was invalid in the original grammar.
    private static let quotedHeader = "[LiveCue TXT 1]"

    /// UTF-8 text content only. The importer supplies the title from the chosen filename.
    public static func export(_ document: ScriptDocument) -> String {
        func structured(quoted: Bool) -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            // String and [String] are always representable in JSON.
            func quote<T: Encodable>(_ value: T) -> String {
                String(decoding: try! encoder.encode(value), as: UTF8.self)
            }
            func field(_ value: String) -> String { quoted ? quote(value) : value }

            var lines = quoted ? [quotedHeader, "[主线]"] : ["[主线]"]
            lines.append(field(document.mainText))
            if !document.questions.isEmpty { lines.append("[问答]") }
            for entry in document.questions {
                lines.append("Q:" + field(entry.question))
                if !entry.keywords.isEmpty {
                    lines.append("K:" + (quoted ? quote(entry.keywords) : entry.keywords.joined(separator: ",")))
                }
                lines.append("A:" + field(entry.answer))
            }
            // A structural LF immediately after a literal CR would become one CRLF.
            let separator = lines.contains { $0.utf8.last == 13 } ? "\r\n" : "\n"
            return lines.joined(separator: separator)
        }

        func sameBytes(_ lhs: String, _ rhs: String) -> Bool { lhs.utf8.elementsEqual(rhs.utf8) }
        let main = document.mainText
        let plain = document.questions.isEmpty ? main : structured(quoted: false)
        // Let the existing import grammar decide which fields need the quoted format.
        if !plain.utf8.starts(with: [0xEF, 0xBB, 0xBF]), !plain.utf8.contains(0),
           let imported = try? parse(plain, title: ""), sameBytes(main, imported.mainText),
           document.questions.elementsEqual(imported.questions, by: { original, parsed in
               sameBytes(original.question, parsed.question) && sameBytes(original.answer, parsed.answer) &&
                   original.keywords.elementsEqual(parsed.keywords, by: sameBytes)
           }) {
            return plain
        }
        return structured(quoted: true)
    }

    public static func parse(_ text: String, title: String) throws -> ScriptDocument {
        let lines = SourceLine.read(text)
        let quoted = lines.count >= 2 && lines[0].body == quotedHeader && lines[1].body == "[主线]"
        func fail(_ index: Int, _ reason: String) -> ScriptParseError {
            .invalid(line: index + 1, reason: reason)
        }
        func decode<T: Decodable>(_ type: T.Type, from value: String, at index: Int) throws -> T {
            do { return try JSONDecoder().decode(type, from: Data(value.utf8)) }
            catch { throw fail(index, "无法读取转义字段，请检查 JSON 引号和转义字符。") }
        }
        let markers = lines.indices.filter { lines[$0].body == "[主线]" || lines[$0].body == "[问答]" }
        if markers.isEmpty {
            guard !CueText.normalized(text).isEmpty else { throw fail(0, "主线不能为空或只有标点。") }
            return ScriptDocument(title: title, mainText: text)
        }
        let first = quoted ? 1 : (lines.firstIndex { !$0.body.trimmingCharacters(in: .whitespaces).isEmpty } ?? 0)
        guard lines[first].body == "[主线]" else { throw fail(first, "结构化稿件必须以独立的 [主线] 行开始。") }
        guard markers.filter({ lines[$0].body == "[主线]" }).count == 1 else {
            throw fail(first, "[主线] 标记只能出现一次。")
        }
        let faqMarkers = markers.filter { lines[$0].body == "[问答]" }
        guard faqMarkers.count <= 1 else { throw fail(faqMarkers[1], "[问答] 标记只能出现一次。") }
        let mainEnd = faqMarkers.first ?? lines.count
        guard mainEnd > first else { throw fail(mainEnd, "[问答] 必须位于 [主线] 之后。") }
        let mainField = SourceLine.join(Array(lines[(first + 1)..<mainEnd]))
        let main = quoted ? try decode(String.self, from: mainField, at: first + 1) : mainField
        guard quoted || !CueText.normalized(main).isEmpty else { throw fail(first, "主线不能为空。") }
        guard let faqStart = faqMarkers.first else {
            return ScriptDocument(title: title, mainText: main)
        }

        var entries: [FAQEntry] = []
        var question: String?
        var keywords: [String] = []
        var answerLines: [SourceLine] = []
        var hasKeywords = false
        var hasAnswer = false
        var questionLine = faqStart

        func finish() throws {
            guard let question = question else { return }
            let answerField = SourceLine.join(answerLines)
            guard hasAnswer, quoted || !CueText.normalized(answerField).isEmpty else {
                throw fail(questionLine, "每个 Q: 都必须有非空的 A: 原文答案。")
            }
            let answer = quoted ? try decode(String.self, from: answerField, at: questionLine) : answerField
            entries.append(FAQEntry(question: question, keywords: keywords, answer: answer))
        }

        for index in (faqStart + 1)..<lines.count {
            let line = lines[index]
            if line.body.hasPrefix("Q:") {
                try finish()
                let value = String(line.body.dropFirst(2))
                guard quoted || !CueText.normalized(value).isEmpty else { throw fail(index, "Q: 问题不能为空。") }
                question = quoted ? try decode(String.self, from: value, at: index) : value
                questionLine = index
                keywords = []
                answerLines = []
                hasKeywords = false
                hasAnswer = false
            } else if line.body.hasPrefix("K:") {
                guard question != nil, !hasKeywords, !hasAnswer else {
                    throw fail(index, "K: 只能在 Q: 后、A: 前出现一次。")
                }
                let value = String(line.body.dropFirst(2))
                keywords = quoted ? try decode([String].self, from: value, at: index)
                    : FAQEntry.keywordFields(value).filter { !$0.isEmpty }
                hasKeywords = true
            } else if line.body.hasPrefix("A:") {
                guard question != nil, !hasAnswer else { throw fail(index, "A: 必须跟在 Q: 后且不能重复。") }
                hasAnswer = true
                answerLines = [SourceLine(body: String(line.body.dropFirst(2)), ending: line.ending)]
            } else if hasAnswer {
                answerLines.append(line)
            } else if !line.body.trimmingCharacters(in: .whitespaces).isEmpty {
                throw fail(index, "问答区需使用 Q:、可选 K:、A:；无法识别的内容不会被丢弃。")
            }
        }
        try finish()
        guard !entries.isEmpty else { throw fail(faqStart, "[问答] 后至少需要一个完整问答。") }
        return ScriptDocument(title: title, mainText: main, questions: entries)
    }
}
