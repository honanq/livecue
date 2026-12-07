import Foundation

public struct FAQEntry: Codable, Equatable, Identifiable {
    public var id: UUID
    public var question: String
    public var keywords: [String]
    public var answer: String

    /// Old documents may contain several aliases in a single keyword field.
    public var searchKeywords: [String] {
        keywords.flatMap { Self.keywordFields($0) }.filter { !$0.isEmpty }
    }

    public static func keywordFields(_ text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ",，、;；"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    public init(id: UUID = UUID(), question: String, keywords: [String] = [], answer: String) {
        self.id = id
        self.question = question
        self.keywords = keywords
        self.answer = answer
    }
}

public struct ScriptDocument: Codable, Equatable, Identifiable {
    public var id: UUID
    public var title: String
    public var mainText: String
    public var questions: [FAQEntry]

    public init(id: UUID = UUID(), title: String, mainText: String, questions: [FAQEntry] = []) {
        self.id = id
        self.title = title
        self.mainText = mainText
        self.questions = questions
    }

    /// Blank lines delimit cards; internal line endings and whitespace remain verbatim.
    public var paragraphs: [String] {
        var result: [String] = []
        var group: [SourceLine] = []
        for line in SourceLine.read(mainText) {
            if line.body.trimmingCharacters(in: .whitespaces).isEmpty {
                if !group.isEmpty { result.append(SourceLine.join(group)); group = [] }
            } else {
                group.append(line)
            }
        }
        if !group.isEmpty { result.append(SourceLine.join(group)) }
        return result
    }
}

public struct CueProgress: Codable, Equatable {
    public var mainIndex: Int
    public var mainOffset: Int
    public var cycle: Int

    public init(mainIndex: Int = 0, mainOffset: Int = 0, cycle: Int = 1) {
        self.mainIndex = mainIndex
        self.mainOffset = mainOffset
        self.cycle = cycle
    }
}

public struct CueCard: Identifiable, Equatable {
    public let id: String
    public let text: String
    public let isAnswer: Bool

    public init(id: String, text: String, isAnswer: Bool) {
        self.id = id
        self.text = text
        self.isAnswer = isAnswer
    }
}

/// Matching-only representation. Never use this value as displayed script text.
public enum CueText {
    public static func normalized(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                  locale: Locale(identifier: "en_US_POSIX"))
        return String(folded.unicodeScalars.filter {
            CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)
        })
    }
}

struct SourceLine {
    var body: String
    var ending: String

    static func read(_ text: String) -> [SourceLine] {
        var lines: [SourceLine] = []
        var body = ""
        for character in text {
            if character == "\n" || character == "\r\n" || character == "\r" {
                lines.append(SourceLine(body: body, ending: String(character)))
                body = ""
            } else {
                body.append(character)
            }
        }
        lines.append(SourceLine(body: body, ending: ""))
        return lines
    }

    /// Exclude only the separator after the last line, never trim source content.
    static func join(_ lines: [SourceLine]) -> String {
        lines.enumerated().map { index, line in
            line.body + (index == lines.count - 1 ? "" : line.ending)
        }.joined()
    }
}
