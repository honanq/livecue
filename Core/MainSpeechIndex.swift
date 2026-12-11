import Foundation

/// A proposed position in the original paragraph, in normalized source characters.
public struct JumpSuggestion: Equatable, Identifiable {
    public let paragraphIndex: Int
    public let offset: Int
    public let preview: String
    /// Stable while fresh speech continues the same pending jump.
    public let id: String
}

/// Constructed once per single-card document. Only a phrase with a unique position can relocate the reader.
struct MainSpeechIndex {
    struct Hit {
        let paragraph: Int
        let speechStart: Int
        let match: CueAlignment.Match

        func prefersContinuation(_ cursor: CueAlignment.Match, in current: Int, from offset: Int) -> Bool {
            if cursor.speechEnd <= speechStart || cursor.speechEnd > match.speechEnd { return true }
            guard cursor.speechEnd == match.speechEnd else { return false }
            if current == paragraph && cursor.offset == match.offset { return true }
            // A coincidental short ending at the cursor cannot outweigh a full distinctive phrase.
            return cursor.offset - offset > match.speechEnd - speechStart
        }
    }

    private enum Seed {
        case unique(paragraph: Int, end: Int)
        case repeated
    }

    private let widths: [Int]
    private let clues: PassageClues
    private let paragraphs: [[Character]]
    private var seeds: [ArraySlice<Character>: Seed] = [:]

    init(_ paragraphs: [[Character]]) {
        self.paragraphs = paragraphs
        clues = PassageClues(paragraphs)
        let short = Set(paragraphs.filter { (4...5).contains($0.count) }.map { $0[...] })
        widths = [6] + Set(short.map(\.count)).sorted(by: >)
        for (paragraph, text) in paragraphs.enumerated() {
            for width in widths where text.count >= width {
                for end in width...text.count {
                    let key = text[(end - width)..<end]
                    guard width == 6 || short.contains(key) else { continue }
                    if seeds[key] == nil { seeds[key] = .unique(paragraph: paragraph, end: end) }
                    else { seeds[key] = .repeated }
                }
            }
        }
    }

    /// Bound both inputs: CueAlignment also inspects its input for spoken-number runs.
    func continuation(in paragraph: Int, offset: Int, evidence: [Character],
                      speech: [Character], from: Int, through limit: Int? = nil) -> CueAlignment.Match? {
        let text = paragraphs[paragraph]
        let end = limit ?? speech.count
        let start = max(from, end - 320)
        guard offset < text.count, start < end else { return nil }
        let base = max(0, offset - 6)
        // The extra character keeps a truncated window from looking like a paragraph ending.
        let target = Array(text[base..<min(text.count, offset + 161)])
        guard var match = CueAlignment.match(target, offset: offset - base, evidence: evidence,
                speech: Array(speech[start..<end]), consumed: 0, canReacquire: false) else { return nil }
        match.offset += base
        match.speechEnd += start
        return match
    }

    func locate(in speech: [Character], from floor: Int, current: Int) -> Hit? {
        let start = max(floor, speech.count - 96)
        let window = Self.automaticWindow(around: current)
        guard let latest = locate(in: speech, from: start, through: speech.count, window: window) else { return nil }
        // Commit an earlier local phrase in the same packet before presenting a distant one.
        if !window.contains(latest.paragraph),
           let prior = locate(in: speech, from: start, through: latest.speechStart, window: window),
           window.contains(prior.paragraph) { return prior }
        return latest
    }

    /// Lower confidence is sufficient for a preview, never for an automatic relocation.
    func earlySuggestion(in speech: [Character], from floor: Int, current: Int) -> (paragraph: Int, offset: Int, speechEnd: Int)? {
        clues.shortHint(in: speech, from: floor, automatic: Self.automaticWindow(around: current))
    }

    // Bound the amount of trailing speech examined by the fuzzy index.
    static let unmatchedTailLimit = 8
    static func automaticWindow(around current: Int) -> ClosedRange<Int> { (current - 1)...(current + 1) }

    private func locate(in speech: [Character], from start: Int, through limit: Int, window: ClosedRange<Int>) -> Hit? {
        let literal = literalHit(in: speech, from: start, through: limit, window: window)
        if let literal, literal.match.speechEnd == limit { return literal }
        guard let candidate = clues.locate(speech, from: start, through: limit, paragraphs: paragraphs),
              candidate.speechEnd > (literal?.match.speechEnd ?? start) else { return literal }
        let text = paragraphs[candidate.paragraph], end = candidate.sourceEnd
        let evidence = Array(text[(end - 2)..<end])
        let match = CueAlignment.Match(offset: end, speechEnd: candidate.speechEnd, completed: end == text.count,
                                       evidence: evidence)
        return Hit(paragraph: candidate.paragraph, speechStart: candidate.speechStart, match: match)
    }

    private func literalHit(in speech: [Character], from start: Int, through limit: Int, window: ClosedRange<Int>) -> Hit? {
        guard limit - start >= 4 else { return nil }
        for end in stride(from: limit, through: start + 4, by: -1) {
            guard let width = widths.first(where: { width in
                guard end - start >= width, case let .unique(paragraph, _)? = seeds[speech[(end - width)..<end]] else { return false }
                return width == 6 || window.contains(paragraph)
            }), case let .unique(paragraph, position)? = seeds[speech[(end - width)..<end]] else { continue }
            let text = paragraphs[paragraph]
            var first = end - width
            var sourceStart = position - width
            while first > start, sourceStart > 0, text[sourceStart - 1] == speech[first - 1] {
                first -= 1
                sourceStart -= 1
            }
            var last = end
            var offset = position
            while last < limit, offset < text.count, text[offset] == speech[last] {
                last += 1
                offset += 1
            }
            // Require more context for a distant suggestion, unless the entire paragraph was spoken.
            guard window.contains(paragraph) || last - first >= 8 || (sourceStart == 0 && offset == text.count) else { continue }
            let evidence = Array(text[(offset - min(6, offset - sourceStart))..<offset])
            let exact = CueAlignment.Match(offset: offset, speechEnd: last, completed: offset == text.count,
                                           evidence: evidence)
            let match = continuation(in: paragraph, offset: offset, evidence: evidence,
                                     speech: speech, from: last, through: limit) ?? exact
            return Hit(paragraph: paragraph, speechStart: first, match: match)
        }
        return nil
    }
}
