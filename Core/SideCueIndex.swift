import Foundation

enum SideSource: Hashable {
    case paragraph(Int)
    case faq(UUID)
}

struct SideCueIndex {
    private struct Posting {
        var ids: [Int] = []
        var faqCount = 0
    }

    private struct Evidence {
        var score = 0
        var pairs = 0
        var shortAnchor = false
        var explicitAlias = false
    }

    private static let topicLeads = ["说一下", "聊一下", "讲一下", "谈一下", "介绍一下", "聊聊", "讲讲", "谈谈", "说说"]

    // Mask spoken framing before forming grams so “怎么” and “可以” cannot nominate a source.
    private static let framing = try! NSRegularExpression(pattern: (topicLeads + [
        "可不可以|能不能|会不会|有没有|是不是|怎么样|为什么|是什么|多少钱|有多少|想知道|我想问",
        "请教一下|请问|请教|麻烦|一下|这个|那个|这些|那些|这款|那款|这种|那种|这样|那样",
        "怎么|怎样|如何|什么|哪些|多少|多久|可以|能否|是否|大家好|大家|欢迎|朋友们|我们|你们|好的",
        "[的了吗呢呀啊吧哦嗯呃哈]"
    ]).joined(separator: "|"))
    private static let questionWords = ["吗", "呢", "么", "几", "如何", "怎样", "多少", "多久", "哪些", "是否",
                                        "能否", "能不能", "可不可以", "有没有", "会不会", "是不是", "请问"]
    private static let queryLimit = 64
    private static let spokenLength = 6

    // A negative owner marks a shared passage or wording from a question or keyword.
    private var spokenOwners: [String: Int] = [:]
    private var sources: [SideSource] = []
    private var bodyTerms: [SideSource: Set<String>] = [:]
    private var exactQuestions: [String: [Int]] = [:]
    private var aliasLengths: Set<Int> = []
    private var aliases: [String: [Int]] = [:]
    // Only configured keywords enter this trie. A nil owner on a terminal means two FAQs share it.
    private struct KeywordNode {
        var children: [Character: Int] = [:]
        var exact = false
        var terminal = false
        var owner: UUID?
    }

    struct KeywordHit {
        let id: UUID?
        let range: Range<Int>
        let exact: Bool
    }

    private var keywordNodes = [KeywordNode()]
    private var longestKeyword = 0
    private var postings: [String: Posting] = [:]

    init(document: ScriptDocument, paragraphs: [String]) {
        // FAQ IDs form a prefix in every posting, including when most main paragraphs share a term.
        for faq in document.questions {
            let question = CueText.normalized(faq.question)
            indexSpoken(question, owner: -1)
            var grams = Self.grams(in: question)
            if !grams.isEmpty, (2...Self.queryLimit).contains(question.count) {
                // Two identical questions suffice to record ambiguity without an unbounded hit list.
                if exactQuestions[question, default: []].count < 2 {
                    exactQuestions[question, default: []].append(sources.count)
                }
            }
            for keyword in Set(faq.searchKeywords.map(CueText.normalized)) where !keyword.isEmpty {
                indexKeyword(keyword, for: faq.id)
                indexSpoken(keyword, owner: -1)
                let terms = Self.grams(in: keyword)
                guard !terms.isEmpty else { continue }
                grams.formUnion(terms)
                let length = keyword.count
                if length <= Self.queryLimit {
                    aliases[keyword, default: []].append(sources.count)
                    aliasLengths.insert(length)
                }
            }
            let answer = CueText.normalized(faq.answer)
            bodyTerms[.faq(faq.id)] = Self.grams(in: answer)
            indexSpoken(answer, owner: sources.count)
            add(.faq(faq.id), grams: grams)
        }
        for (index, paragraph) in paragraphs.enumerated() {
            let body = CueText.normalized(paragraph)
            indexSpoken(body, owner: sources.count)
            let terms = Self.grams(in: body)
            bodyTerms[.paragraph(index)] = terms
            add(.paragraph(index), grams: terms)
        }
    }

    private mutating func indexKeyword(_ keyword: String, for id: UUID) {
        var chars = Array(keyword)
        insertKeyword(chars, id: id, exact: true)
        // Allow one medial 的 between two multi-character Chinese terms, only in a short distinctive alias.
        guard (4...12).contains(chars.count), Set(chars).count >= 4,
              chars.allSatisfy({ $0.unicodeScalars.count == 1 && (0x3400...0x9FFF).contains($0.unicodeScalars.first!.value) }) else { return }
        if let particle = chars.firstIndex(of: "的") {
            guard particle >= 2, chars.count - particle >= 3, chars.lastIndex(of: "的") == particle else { return }
            chars.remove(at: particle)
            if Set(chars).count >= 4 { insertKeyword(chars, id: id, exact: false) }
        } else {
            for split in 2...(chars.count - 2) {
                var variant = chars
                variant.insert("的", at: split)
                insertKeyword(variant, id: id, exact: false)
            }
        }
    }

    private mutating func insertKeyword(_ chars: [Character], id: UUID, exact: Bool) {
        var node = 0
        for char in chars.reversed() {
            if let next = keywordNodes[node].children[char] { node = next }
            else {
                let next = keywordNodes.count
                keywordNodes[node].children[char] = next
                keywordNodes.append(KeywordNode())
                node = next
            }
        }
        if !keywordNodes[node].terminal || (exact && !keywordNodes[node].exact) {
            keywordNodes[node].terminal = true
            keywordNodes[node].exact = exact
            keywordNodes[node].owner = id
        } else if exact == keywordNodes[node].exact, keywordNodes[node].owner != id {
            keywordNodes[node].owner = nil
        }
        longestKeyword = max(longestKeyword, chars.count)
    }

    /// The lookbehind completes aliases across cumulative partials. Edits must intersect the changed text.
    func keywordHits(in speech: [Character], changed: Range<Int>, after frontier: Int, floor: Int) -> [KeywordHit] {
        guard longestKeyword > 0, !changed.isEmpty, frontier < speech.count else { return [] }
        let lower = max(frontier, changed.lowerBound, floor) + 1
        let upper = min(speech.count, changed.upperBound + longestKeyword - 1)
        guard lower <= upper else { return [] }
        var result: [KeywordHit] = []
        for end in lower...upper {
            var node = 0
            for start in stride(from: end - 1, through: max(floor, end - longestKeyword), by: -1) {
                guard let next = keywordNodes[node].children[speech[start]] else { break }
                node = next
                let entry = keywordNodes[node]
                guard entry.terminal, start < changed.upperBound else { continue }
                let hit = KeywordHit(id: entry.owner, range: start..<end, exact: entry.exact)
                if let last = result.last, last.range.overlaps(hit.range) {
                    if last.exact != hit.exact {
                        if hit.exact { result[result.count - 1] = hit }
                    } else if hit.range.count > last.range.count {
                        result[result.count - 1] = hit
                    } else if hit.range.count == last.range.count, hit.id != last.id {
                        result[result.count - 1] = KeywordHit(id: nil, range: last.range.lowerBound..<end, exact: hit.exact)
                    }
                } else { result.append(hit) }
            }
        }
        return result
    }

    private mutating func indexSpoken(_ normalized: String, owner: Int) {
        let characters = Array(normalized)
        guard characters.count >= Self.spokenLength else { return }
        for end in Self.spokenLength...characters.count {
            let anchor = String(characters[(end - Self.spokenLength)..<end])
            spokenOwners[anchor] = spokenOwners[anchor, default: owner] == owner ? owner : -1
        }
    }

    /// Only the newest literal suffix can nominate a body. All main and side sources compete.
    func spokenSource(_ speech: String) -> SideSource? {
        let tail = CueText.normalized(String(speech.suffix(Self.queryLimit)))
        let anchor = String(tail.suffix(Self.spokenLength))
        guard let id = spokenOwners[anchor], id >= 0, Set(anchor).count >= 4,
              Self.grams(in: anchor).count >= 3 else { return nil }
        return sources[id]
    }

    private mutating func add(_ source: SideSource, grams: Set<String>) {
        let id = sources.count
        sources.append(source)
        for gram in grams {
            postings[gram, default: Posting()].ids.append(id)
            if case .faq = source { postings[gram, default: Posting()].faqCount += 1 }
        }
    }

    private static func grams(in normalized: String) -> Set<String> {
        let range = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        let text = framing.stringByReplacingMatches(in: normalized, range: range, withTemplate: " ")
        var result: Set<String> = []
        for part in text.split(separator: " ") {
            let characters = Array(part)
            guard characters.count >= 2 else { continue }
            for i in 1..<characters.count {
                if characters[i - 1] != characters[i] {
                    result.insert(String(characters[(i - 1)...i]))
                }
                if i >= 2, characters[i - 2] != characters[i] {
                    result.insert(String(characters[(i - 2)...i]))
                }
            }
        }
        return result
    }

    /// A topical match can keep the main card on screen without guessing a reading offset.
    func matchesMainTopic(_ speech: String, paragraph index: Int) -> Bool {
        guard let mainTerms = bodyTerms[.paragraph(index)] else { return false }
        let query = CueText.normalized(String(speech.suffix(Self.queryLimit)))
        let terms = Self.grams(in: query)
        let focused = terms.count == 1 && (Self.topicLeads.contains { query.contains($0) } ||
            Self.questionWords.contains { query.contains($0) })
        var pairs = 0
        for term in terms where term.count == 2 && mainTerms.contains(term) {
            pairs += 1
            // One pair needs an explicit topic/question cue or a configured alias.
            if pairs >= 2 || focused || aliases[term] != nil { return true }
        }
        return false
    }

    func match(_ speech: String, excludingMain: Int, faqOnly: Bool = false, whileReading active: SideSource? = nil) -> SideSource? {
        let fresh = String(speech.suffix(Self.queryLimit))
        let query = CueText.normalized(fresh)
        let terms = Self.grams(in: query)
        guard !terms.isEmpty else { return nil }
        let isQuestion = fresh.contains("?") || fresh.contains("？") || Self.questionWords.contains { query.contains($0) }
        let topicLead = Self.topicLeads.contains { query.contains($0) }
        let focusedTopic = terms.count == 1 && (isQuestion || topicLead)
        // In ordinary narration, words shared with the unfinished card cannot support a switch.
        let shared = isQuestion || topicLead ? nil : active.flatMap { bodyTerms[$0] }
        let exact = exactQuestions[query] ?? []
        guard exact.count < 2 else { return nil }
        var evidence: [Int: Evidence] = [:]
        if let id = exact.first {
            evidence[id] = Evidence(score: 64, pairs: 0, shortAnchor: true)
        }
        let characters = Array(query)
        for length in aliasLengths where length <= characters.count {
            for start in 0...(characters.count - length) {
                let alias = String(characters[start..<(start + length)])
                guard let ids = aliases[alias], ids.count <= 128 else { continue }
                if let shared, Self.grams(in: alias).isSubset(of: shared) { continue }
                for id in ids { evidence[id, default: Evidence()].explicitAlias = true }
            }
        }
        for term in terms where shared?.contains(term) != true {
            guard let posting = postings[term] else { continue }
            let count = faqOnly ? posting.faqCount : posting.ids.count
            // Very common grams neither distinguish sources nor justify scanning unbounded postings per partial.
            guard count > 0, count <= 128 else { continue }
            let weight = max(1, Int(12.0 / sqrt(Double(count))))
            let isPair = term.count == 2
            for id in posting.ids.prefix(count) where sources[id] != .paragraph(excludingMain) {
                var match = evidence[id, default: Evidence()]
                match.score += weight
                if isPair { match.pairs += 1 }
                if focusedTopic { match.shortAnchor = true }
                evidence[id] = match
            }
        }

        var bestID: Int?
        var bestScore = 0
        var secondScore = 0
        // A configured alias in a question favors FAQ over narration. Other FAQs still compete on equal terms.
        let preferFAQ = isQuestion && evidence.values.contains { $0.explicitAlias }
        for (id, match) in evidence {
            if preferFAQ, case .paragraph = sources[id] { continue }
            let score = match.explicitAlias && (preferFAQ || faqOnly) ? max(4, match.score) : match.score
            if score > bestScore {
                secondScore = bestScore
                bestScore = score
                bestID = (match.explicitAlias || match.shortAnchor || match.pairs >= 2) ? id : nil
            } else {
                secondScore = max(secondScore, score)
            }
        }
        // Count weak competitors too. A shared alias alone cannot win by being explicitly tagged.
        guard let id = bestID, bestScore - secondScore >= max(3, secondScore / 10) else { return nil }
        return sources[id]
    }
}
