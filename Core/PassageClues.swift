import Foundation

/// Lexical fallback for spoken paraphrases. It anchors progress only at words present in the source.
struct PassageClues {
    private struct Position {
        let paragraph: Int
        let start: Int
    }

    struct Hit {
        let paragraph: Int
        let sourceEnd: Int
        let speechStart: Int
        let speechEnd: Int
        let score: Int
        let sourceSpan: Int
    }

    private typealias Pair = ArraySlice<Character>
    private static let stopWords = Set("我们 你们 他们 你看 大家 可以 这个 那个 这款 好的 就是 还是 这里 里面 外面 然后 那么 一下 一个 真的 觉得 有点 比较 非常 很好 如果 因为 所以 这样 那样 来说 的话".split(separator: " ").map { Array(String($0))[...] })
    private static let limit = 48
    private static let particles = Set("的了嘛吗啊嗯呃哦呢吧")
    private var postings: [Pair: [Position]] = [:]

    init(_ paragraphs: [[Character]]) {
        for (paragraph, text) in paragraphs.enumerated() where text.count >= 2 {
            for start in 0..<(text.count - 1) {
                let pair = text[start..<(start + 2)]
                guard Self.useful(pair) else { continue }
                // One extra entry marks overly frequent pairs. Exclude those from retrieval.
                if (postings[pair]?.count ?? 0) <= Self.limit {
                    postings[pair, default: []].append(Position(paragraph: paragraph, start: start))
                }
            }
        }
    }

    private static func useful(_ pair: Pair) -> Bool {
        pair.first != pair.last && !stopWords.contains(pair) && pair.allSatisfy {
            !particles.contains($0) && ($0.isLetter || $0.isNumber)
        }
    }

    /// A short word can offer a tap target without moving the reader. All occurrences must belong to one paragraph.
    func shortHint(in speech: [Character], from floor: Int, automatic: ClosedRange<Int>) -> (paragraph: Int, offset: Int, speechEnd: Int)? {
        let start = max(floor, speech.count - 9)
        guard speech.count - start >= 2 else { return nil }
        for end in stride(from: speech.count, through: start + 2, by: -1) {
            let word = speech[(end - 2)..<end]
            guard let positions = postings[word], positions.count <= Self.limit, let first = positions.first else { continue }
            // A recent shared word is ambiguous. Do not fall back to an older unrelated topic.
            guard !automatic.contains(first.paragraph), positions.allSatisfy({ $0.paragraph == first.paragraph }) else { return nil }
            return (first.paragraph, first.start + 2, end)
        }
        return nil
    }

    func locate(_ speech: [Character], from floor: Int, through limit: Int, paragraphs: [[Character]]) -> Hit? {
        let start = max(floor, limit - 24)
        guard limit - start >= 4 else { return nil }
        // A short ASR filler may follow the last topic word. Never let old evidence in a long packet lead.
        for end in stride(from: limit, through: max(start + 4, limit - MainSpeechIndex.unmatchedTailLimit + 1), by: -1) {
            let last = speech[(end - 2)..<end]
            guard let locations = postings[last], locations.count <= Self.limit else { continue }
            var byParagraph: [Int: Hit] = [:]
            var ambiguousPosition = Set<Int>()
            for location in locations {
                let text = paragraphs[location.paragraph]
                let low = max(0, location.start - 24), high = min(text.count - 2, location.start + 16)
                // A second (and optionally third) distinct non-overlapping word must agree nearby.
                // Scoring localized evidence allows inserted particles, omissions and changed word order.
                var used = Set([last]), sourceStarts = [location.start]
                var q = end - 4, first = end - 2, score = 0
                while q >= start && used.count < 4 {
                    let word = speech[q..<(q + 2)]
                    if !used.contains(word), let entries = postings[word], entries.count <= Self.limit {
                        var nearest: Int?
                        for p in low...high where text[p..<(p + 2)].elementsEqual(word) && sourceStarts.allSatisfy({ abs(p - $0) >= 2 }) {
                            // Prefer the nearest source occurrence; preserve a penalty for reversed evidence.
                            if nearest == nil || abs(p - location.start) < abs(nearest! - location.start) { nearest = p }
                        }
                        if let p = nearest {
                            let gap = abs(p - location.start)
                            score += 14 - min(6, gap / 4) - (p > location.start ? 2 : 0)
                            used.insert(word); sourceStarts.append(p); first = q
                            q -= 2
                            continue
                        }
                    }
                    q -= 1
                }
                guard used.count >= 2, Set(used.flatMap { $0 }).count >= 4 else { continue }
                // For just two pairs, accept a compact phrase; distant incidental pairs need corroboration.
                if used.count == 2 && (end - first > 14 || abs(sourceStarts[1] - location.start) > 14) { continue }
                var run = 2
                while end - run > start && location.start + 2 > run &&
                        speech[end - run - 1] == text[location.start + 1 - run] { run += 1 }
                score += min(8, run) + max(0, 4 - (end - first) / 5)
                let hit = Hit(paragraph: location.paragraph, sourceEnd: location.start + 2,
                              speechStart: min(first, end - run), speechEnd: end, score: score,
                              sourceSpan: (sourceStarts.max()! - sourceStarts.min()!) + 2)
                if let old = byParagraph[location.paragraph] {
                    if old.score == score {
                        if old.sourceSpan == hit.sourceSpan && old.sourceEnd != hit.sourceEnd { ambiguousPosition.insert(location.paragraph) }
                        if old.sourceSpan <= hit.sourceSpan { continue }
                    } else if old.score > score { continue }
                }
                ambiguousPosition.remove(location.paragraph)
                byParagraph[location.paragraph] = hit
            }
            let ranked = byParagraph.values.sorted { $0.score > $1.score }
            if let best = ranked.first {
                guard !ambiguousPosition.contains(best.paragraph) else { return nil }
                if ranked.count > 1 && best.score - ranked[1].score < max(5, best.score / 5) { return nil }
                return best
            }
        }
        return nil
    }
}
