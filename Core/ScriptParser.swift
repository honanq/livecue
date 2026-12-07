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
    public static func parse(_ text: String, title: String) throws -> ScriptDocument {
        let lines = SourceLine.read(text)
        func fail(_ index: Int, _ reason: String) -> ScriptParseError {
            .invalid(line: index + 1, reason: reason)
        }
        let markers = lines.indices.filter { lines[$0].body == "[主线]" || lines[$0].body == "[问答]" }
        if markers.isEmpty {
            guard !CueText.normalized(text).isEmpty else { throw fail(0, "主线不能为空或只有标点。") }
            return ScriptDocument(title: title, mainText: text)
        }
        let first = lines.firstIndex { !$0.body.trimmingCharacters(in: .whitespaces).isEmpty } ?? 0
        guard lines[first].body == "[主线]" else { throw fail(first, "结构化稿件必须以独立的 [主线] 行开始。") }
        guard markers.filter({ lines[$0].body == "[主线]" }).count == 1 else {
            throw fail(first, "[主线] 标记只能出现一次。")
        }
        let faqMarkers = markers.filter { lines[$0].body == "[问答]" }
        guard faqMarkers.count <= 1 else { throw fail(faqMarkers[1], "[问答] 标记只能出现一次。") }
        let mainEnd = faqMarkers.first ?? lines.count
        guard mainEnd > first else { throw fail(mainEnd, "[问答] 必须位于 [主线] 之后。") }
        let main = SourceLine.join(Array(lines[(first + 1)..<mainEnd]))
        guard !CueText.normalized(main).isEmpty else { throw fail(first, "主线不能为空。") }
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
            guard hasAnswer, !CueText.normalized(SourceLine.join(answerLines)).isEmpty else {
                throw fail(questionLine, "每个 Q: 都必须有非空的 A: 原文答案。")
            }
            entries.append(FAQEntry(question: question, keywords: keywords, answer: SourceLine.join(answerLines)))
        }

        for index in (faqStart + 1)..<lines.count {
            let line = lines[index]
            if line.body.hasPrefix("Q:") {
                try finish()
                let value = String(line.body.dropFirst(2))
                guard !CueText.normalized(value).isEmpty else { throw fail(index, "Q: 问题不能为空。") }
                question = value
                questionLine = index
                keywords = []
                answerLines = []
                hasKeywords = false
                hasAnswer = false
            } else if line.body.hasPrefix("K:") {
                guard question != nil, !hasKeywords, !hasAnswer else {
                    throw fail(index, "K: 只能在 Q: 后、A: 前出现一次。")
                }
                keywords = String(line.body.dropFirst(2)).components(separatedBy: CharacterSet(charactersIn: ",，"))
                    .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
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
