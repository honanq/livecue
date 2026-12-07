import Foundation

/// Synchronous, deterministic state machine. Call on one executor (the UI uses MainActor).
public final class CueEngine {
    public let document: ScriptDocument
    public private(set) var progress: CueProgress
    public private(set) var activeAnswerID: UUID?
    public private(set) var notice: String?

    /// Normalized source-character offset in the currently displayed main/FAQ card.
    public var activeOffset: Int { activeAnswerID == nil ? progress.mainOffset : answerOffset }

    private let paragraphs: [String]
    private let main: [[Character]]
    private var answerOffset = 0
    private var mainEvidence: [Character] = []
    private var answerEvidence: [Character] = []
    private var segment: UUID?
    private var retiredSegments = Set<UUID>()
    private var snapshot: [Character] = []
    private var consumed = 0
    private var controlFrontier = 0
    private var pendingQuestion = false
    private var canReacquire = true

    public init(document: ScriptDocument, progress: CueProgress = CueProgress()) {
        self.document = document
        let rawParagraphs = document.paragraphs
        let normalized = rawParagraphs.map { Array(CueText.normalized($0)) }
        paragraphs = rawParagraphs
        main = normalized
        let index = min(max(0, progress.mainIndex), max(0, normalized.count - 1))
        let length = normalized.isEmpty ? 0 : normalized[index].count
        let savedOffset = min(max(0, progress.mainOffset), max(0, length - 1))
        self.progress = CueProgress(mainIndex: index, mainOffset: savedOffset, cycle: max(1, progress.cycle))
        if savedOffset > 0 {
            // The persisted offset is already confirmed. Carry its short prefix into the first new utterance.
            mainEvidence = Array(normalized[index][max(0, savedOffset - 6)..<savedOffset])
        }
    }

    /// Count is clamped to 3...5. IDs distinguish repeated cards across loop boundaries.
    public func cards(count: Int) -> [CueCard] {
        let count = min(5, max(3, count))
        var cards: [CueCard] = []
        if let answer = activeAnswer {
            cards.append(CueCard(id: "answer-\(answer.id)", text: answer.answer, isAnswer: true))
        }
        guard !paragraphs.isEmpty else { return cards }
        var index = progress.mainIndex
        var cycle = progress.cycle
        while cards.count < count {
            let suffix = cycle == Int.max ? "-\(cards.count)" : ""
            cards.append(CueCard(id: "main-\(document.id)-\(cycle)-\(index)\(suffix)",
                                 text: paragraphs[index], isAnswer: false))
            index += 1
            if index == paragraphs.count { index = 0; cycle = increment(cycle) }
        }
        return cards
    }

    public func next() {
        if activeAnswerID != nil { activeAnswerID = nil; answerOffset = 0 }
        else { advanceMain() }
        notice = nil
        fence()
    }

    public func previous() {
        activeAnswerID = nil
        answerOffset = 0
        if !main.isEmpty {
            if progress.mainIndex > 0 { progress.mainIndex -= 1 }
            else if progress.cycle > 1 {
                progress.mainIndex = main.count - 1
                progress.cycle -= 1
            }
            progress.mainOffset = 0
            mainEvidence = []
        }
        notice = nil
        fence()
    }

    public func restart() {
        progress = CueProgress()
        mainEvidence = []
        activeAnswerID = nil
        answerOffset = 0
        notice = nil
        fence()
    }

    public func answer(_ id: UUID) {
        guard document.questions.contains(where: { $0.id == id }) else {
            notice = "没有找到这条原文答案，请选择已有问答。"
            fence()
            return
        }
        activeAnswerID = id
        answerOffset = 0
        answerEvidence = []
        notice = nil
        fence()
    }

    public func returnToMain() {
        activeAnswerID = nil
        answerOffset = 0
        notice = nil
        fence()
    }

    public func ask(_ question: String) {
        if let entry = matchingFAQ(CueText.normalized(question)) { answer(entry.id) }
        else {
            notice = "未找到可靠匹配的原文答案；可选择已有问答，或返回主线。"
            fence()
        }
    }

    public func clearNotice() { notice = nil }

    public func ingest(_ transcript: String, segmentID: UUID) {
        let incoming = Array(CueText.normalized(transcript))
        // Empty renewal callbacks must not retire an active recognizer or move progress.
        guard !incoming.isEmpty else { return }
        if segment != segmentID {
            guard !retiredSegments.contains(segmentID) else { return }
            if let segment = segment { retiredSegments.insert(segment) }
            segment = segmentID
            canReacquire = true
            consumed = 0
            controlFrontier = 0
            pendingQuestion = false
            if !snapshot.isEmpty, incoming.starts(with: snapshot) {
                consumed = snapshot.count
                controlFrontier = snapshot.count
                if incoming == snapshot { return }
            } else {
                snapshot = []
            }
        }
        guard incoming != snapshot else { return }
        consumed = remap(consumed, from: snapshot, to: incoming)
        let oldControl = remap(controlFrontier, from: snapshot, to: incoming)
        snapshot = incoming
        controlFrontier = incoming.count

        let restartWords = Array("从头再讲一遍")
        if let range = lastOccurrence(restartWords, in: incoming), range.upperBound > oldControl {
            restart()
            return
        }

        let cue = ["有人问", "观众问", "请问"].compactMap {
            lastOccurrence(Array($0), in: incoming)
        }.max { $0.lowerBound < $1.lowerBound }
        let canResumeMain = pendingQuestion && activeAnswerID == nil && !main.isEmpty &&
            align(main[progress.mainIndex], offset: progress.mainOffset, evidence: mainEvidence) != nil
        if let cue = cue, (cue.upperBound > oldControl || pendingQuestion),
           !canResumeMain, !isScriptQuestion(incoming, cue: cue) {
            if !pendingQuestion { consumed = incoming.count }
            pendingQuestion = true
            let question = String(incoming[cue.upperBound...])
            if let entry = matchingFAQ(question) { answer(entry.id) }
            else if question.count >= 4 {
                notice = "未找到可靠匹配的原文答案；可选择已有问答，或返回主线。"
            }
            return
        }
        pendingQuestion = false
        if canResumeMain { notice = nil }

        if let answer = activeAnswer {
            let target = Array(CueText.normalized(answer.answer))
            guard let match = align(target, offset: answerOffset, evidence: answerEvidence) else { return }
            consumed = match.speechEnd
            answerOffset = match.offset
            answerEvidence = match.evidence
            guard match.completed else { return }
            activeAnswerID = nil
            answerOffset = 0
        }
        // Only the current and two following cards can advance in one partial callback.
        for _ in 0..<3 {
            guard !main.isEmpty else { return }
            guard let match = align(main[progress.mainIndex], offset: progress.mainOffset, evidence: mainEvidence) else {
                if reanchorNext() { continue }
                return
            }
            consumed = match.speechEnd
            progress.mainOffset = match.offset
            mainEvidence = match.evidence
            canReacquire = true
            guard match.completed else {
                if reanchorNext() { continue }
                return
            }
            let oldCycle = progress.cycle
            advanceMain()
            if progress.cycle != oldCycle || progress.cycle == Int.max {
                // A cumulative transcript may not replay another lap at this boundary.
                consumed = incoming.count
                return
            }
        }
        // Do not replay an unusually large batch on its next tiny revision.
        consumed = incoming.count
    }

    private var activeAnswer: FAQEntry? {
        document.questions.first { $0.id == activeAnswerID }
    }

    private func increment(_ value: Int) -> Int { value == Int.max ? value : value + 1 }

    private func advanceMain() {
        guard !main.isEmpty else { return }
        progress.mainOffset = 0
        mainEvidence = []
        if progress.mainIndex + 1 < main.count { progress.mainIndex += 1 }
        else { progress.mainIndex = 0; progress.cycle = increment(progress.cycle) }
    }

    private func fence() {
        consumed = snapshot.count
        controlFrontier = snapshot.count
        pendingQuestion = false
        canReacquire = false
    }

    /// Translate a consumed boundary across a single revised region; ambiguous edits are fenced.
    private func remap(_ boundary: Int, from old: [Character], to new: [Character]) -> Int {
        var prefix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        if boundary <= prefix { return boundary }
        // ASR can insert a filler before an unchanged consumed anchor while also appending speech.
        let anchorLength = min(12, boundary)
        if anchorLength >= 4, new.count >= anchorLength {
            let anchor = old[(boundary - anchorLength)..<boundary]
            let lower = max(0, boundary - anchorLength - 24)
            let upper = min(new.count - anchorLength, boundary + 24)
            if lower <= upper {
                for start in lower...upper where new[start..<(start + anchorLength)].elementsEqual(anchor) {
                    return start + anchorLength
                }
            }
        }
        var suffix = 0
        while suffix < min(old.count, new.count) - prefix,
              old[old.count - suffix - 1] == new[new.count - suffix - 1] { suffix += 1 }
        let oldEnd = old.count - suffix
        let newEnd = new.count - suffix
        if boundary >= oldEnd { return min(new.count, newEnd + boundary - oldEnd) }
        return newEnd
    }

    private func lastOccurrence(_ needle: [Character], in text: [Character]) -> Range<Int>? {
        guard !needle.isEmpty, text.count >= needle.count else { return nil }
        for start in stride(from: text.count - needle.count, through: 0, by: -1) {
            if text[start..<(start + needle.count)].elementsEqual(needle) { return start..<(start + needle.count) }
        }
        return nil
    }

    private func isScriptQuestion(_ speech: [Character], cue: Range<Int>) -> Bool {
        let target = activeAnswer.map { Array(CueText.normalized($0.answer)) }
            ?? (main.isEmpty ? [] : main[progress.mainIndex])
        let phrase = Array(speech[cue.lowerBound...])
        // An explicit cue that is literally the current script is narration, not a new FAQ.
        guard !phrase.isEmpty else { return false }
        return lastOccurrence(phrase, in: target) != nil
    }

    private func matchingFAQ(_ raw: String) -> FAQEntry? {
        let query = CueText.normalized(raw)
        guard query.count >= 2 else { return nil }
        var best: (entry: FAQEntry, score: Int)?
        var tied = false
        for entry in document.questions {
            let question = CueText.normalized(entry.question)
            var score = 0
            if question.count >= 2, query == question { score = 1000 + question.count }
            else if question.count >= 4, query.contains(question) { score = 500 + question.count }
            let hits = entry.keywords.map(CueText.normalized).filter { $0.count >= 2 && query.contains($0) }
            if !hits.isEmpty { score = max(score, 100 + Set(hits).reduce(0) { $0 + $1.count }) }
            guard score > 0 else { continue }
            if score > (best?.score ?? 0) { best = (entry, score); tied = false }
            else if score == best?.score { tied = true }
        }
        return tied ? nil : best?.entry
    }

    private func align(_ target: [Character], offset: Int, evidence: [Character]) -> CueAlignment.Match? {
        CueAlignment.match(target, offset: offset, evidence: evidence, speech: snapshot,
                           consumed: consumed, canReacquire: canReacquire)
    }

    /// A missed tail may hand off only to the immediate next card's distinctive literal opening.
    private func reanchorNext() -> Bool {
        guard canReacquire, activeAnswerID == nil, mainEvidence.count >= 6,
              progress.mainOffset > 0, main[progress.mainIndex].count - progress.mainOffset <= 12,
              progress.mainIndex + 1 < main.count else { return false }
        let current = main[progress.mainIndex]
        let next = main[progress.mainIndex + 1]
        var common = 0
        while common < min(current.count, next.count), current[common] == next[common] { common += 1 }
        // Repeated generic openings alone cannot discard the unread unique ending.
        let length = max(8, common + 6)
        guard length <= min(48, next.count), consumed + length <= snapshot.count else { return false }
        let anchor = next.prefix(length)
        if lastOccurrence(Array(anchor), in: current) != nil { return false }
        let upper = min(snapshot.count - length, consumed + 320)
        for start in consumed...upper where snapshot[start..<(start + length)].elementsEqual(anchor) {
            advanceMain()
            consumed = start
            return true
        }
        return false
    }
}
