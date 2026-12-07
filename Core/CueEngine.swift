import Foundation

/// Synchronous, deterministic state machine. Call on one executor (the UI uses MainActor).
public final class CueEngine {
    public let document: ScriptDocument
    public private(set) var progress: CueProgress
    public private(set) var secondaryOffset = 0
    public private(set) var notice: String?

    public var activeAnswerID: UUID? {
        if case let .faq(id)? = secondarySource { return id }
        return nil
    }

    public var secondaryCard: CueCard? {
        switch secondarySource {
        case let .paragraph(index):
            return CueCard(id: "side-\(document.id)-\(index)", text: paragraphs[index], isAnswer: false)
        case let .faq(id):
            guard let entry = questions[id] else { return nil }
            return CueCard(id: "answer-\(id)", text: entry.answer, isAnswer: true)
        case nil: return nil
        }
    }

    /// Normalized source-character offset for legacy callers displaying the active card first.
    public var activeOffset: Int { secondarySource == nil ? progress.mainOffset : secondaryOffset }

    private let paragraphs: [String]
    private let main: [[Character]]
    private let questions: [UUID: FAQEntry]
    private let sideIndex: SideCueIndex
    private var secondarySource: SideSource?
    private var secondaryTarget: [Character] = []
    private var secondaryEvidence: [Character] = []
    private var paragraphLead: [Character] = []
    private var mainEvidence: [Character] = []
    private var segment: UUID?
    private var retiredSegments = Set<UUID>()
    private var snapshot: [Character] = []
    private var consumed = 0
    // A topic can be resolved before there are enough words to align a reading position.
    private var mainTopicEnd = 0
    private var controlFrontier = 0
    // Retain the confirmed prefix across an ASR rollback and its subsequent restoration.
    private var retracted: ArraySlice<Character> = []
    private var canReacquire = true

    public init(document: ScriptDocument, progress: CueProgress = CueProgress()) {
        self.document = document
        let rawParagraphs = document.paragraphs
        let normalized = rawParagraphs.map { Array(CueText.normalized($0)) }
        paragraphs = rawParagraphs
        main = normalized
        sideIndex = SideCueIndex(document: document, paragraphs: rawParagraphs)
        questions = Dictionary(document.questions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let index = min(max(0, progress.mainIndex), max(0, normalized.count - 1))
        let length = normalized.isEmpty ? 0 : normalized[index].count
        let savedOffset = min(max(0, progress.mainOffset), max(0, length - 1))
        self.progress = CueProgress(mainIndex: index, mainOffset: savedOffset, cycle: max(1, progress.cycle))
        if savedOffset > 0 {
            // The persisted offset is already confirmed. Carry its short prefix into the first new utterance.
            mainEvidence = Array(normalized[index][max(0, savedOffset - 6)..<savedOffset])
        }
    }

    /// Legacy deck with the active secondary card at the front.
    public func cards(count: Int) -> [CueCard] {
        let deck = mainCards(count: count)
        guard let secondaryCard = secondaryCard else { return deck }
        return [secondaryCard] + deck.prefix(min(5, max(3, count)) - 1)
    }

    /// Count is clamped to 3...5. IDs distinguish repeated cards across loop boundaries.
    public func mainCards(count: Int) -> [CueCard] {
        let count = min(5, max(3, count))
        var cards: [CueCard] = []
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
        if secondarySource != nil { clearSecondary() }
        else { advanceMain() }
        notice = nil
        fence()
    }

    public func previous() {
        clearSecondary()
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
        clearSecondary()
        notice = nil
        fence()
    }

    public func answer(_ id: UUID) {
        guard questions[id] != nil else {
            notice = "没有找到这条原文答案，请选择已有问答。"
            fence()
            return
        }
        openSecondary(.faq(id))
        fence()
    }

    public func returnToMain() {
        clearSecondary()
        notice = nil
        fence()
    }

    public func ask(_ question: String) {
        if case let .faq(id)? = sideIndex.match(question, excludingMain: progress.mainIndex, faqOnly: true) {
            answer(id)
        } else {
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
            if !incoming.starts(with: snapshot), !snapshot.starts(with: incoming),
               retracted.isEmpty || !incoming.starts(with: retracted) {
                snapshot = []
                retracted = []
                consumed = 0
                mainTopicEnd = 0
                controlFrontier = 0
            }
        }
        guard incoming != snapshot else { return }
        if incoming.count < consumed, snapshot.starts(with: incoming), consumed > retracted.count {
            retracted = snapshot.prefix(consumed)
        }
        var restored = 0
        if !retracted.isEmpty {
            if retracted.starts(with: incoming) { restored = incoming.count }
            else if incoming.starts(with: retracted) { restored = retracted.count; retracted = [] }
            else { retracted = [] }
        }
        consumed = max(restored, remap(consumed, from: snapshot, to: incoming))
        mainTopicEnd = remap(mainTopicEnd, from: snapshot, to: incoming)
        let oldControl = max(restored, remap(controlFrontier, from: snapshot, to: incoming))
        snapshot = incoming
        controlFrontier = incoming.count

        let restartWords = Array("从头再讲一遍")
        if let range = lastOccurrence(restartWords, in: incoming), range.upperBound > oldControl {
            restart()
            return
        }

        if secondarySource != nil, followSecondary() { return }
        // Only the current and two following main cards can advance in one callback.
        for _ in 0..<3 {
            guard let match = mainMatch() else {
                if reanchorNext() { continue }
                routeUnmatched()
                return
            }
            if !isClear(match, from: progress.mainOffset), !isAdjacent(match, from: progress.mainOffset) {
                if reanchorNext() { continue }
                if routeUnmatched() || !match.completed { return }
            }
            consumed = match.speechEnd
            progress.mainOffset = match.offset
            mainEvidence = match.evidence
            canReacquire = true
            notice = nil
            guard match.completed else {
                if reanchorNext() { continue }
                routeUnmatched()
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

    private func openSecondary(_ source: SideSource) {
        switch source {
        case let .paragraph(index): secondaryTarget = main[index]
        case let .faq(id):
            guard let entry = questions[id] else { return }
            secondaryTarget = Array(CueText.normalized(entry.answer))
        }
        secondarySource = source
        secondaryOffset = 0
        secondaryEvidence = []
        paragraphLead = []
        notice = nil
    }

    private func clearSecondary() {
        secondarySource = nil
        secondaryTarget = []
        secondaryOffset = 0
        secondaryEvidence = []
        paragraphLead = []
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

    private func mainMatch() -> CueAlignment.Match? {
        guard !main.isEmpty else { return nil }
        return align(main[progress.mainIndex], offset: progress.mainOffset, evidence: mainEvidence)
    }

    private func isClear(_ match: CueAlignment.Match, from offset: Int) -> Bool {
        match.offset - offset >= 4
    }

    private func isAdjacent(_ match: CueAlignment.Match, from offset: Int) -> Bool {
        let length = match.offset - offset
        // One common character can be the beginning of a different topic on the next partial.
        return (length >= 2 || match.completed) && match.speechEnd - consumed == length
    }

    private func resumesMain() -> Bool {
        guard let match = mainMatch() else { return false }
        if isClear(match, from: progress.mainOffset) { return true }
        guard match.completed else { return false }
        if match.offset - progress.mainOffset >= 2, isAdjacent(match, from: progress.mainOffset) { return true }
        // The final word alone is ambiguous. The next card's literal opening confirms the return.
        let next = (progress.mainIndex + 1) % main.count
        let opening = main[next].prefix(4)
        return opening.count == 4 && snapshot[match.speechEnd...].starts(with: opening)
    }

    /// Return false to give the remaining speech to the main reader in this same callback.
    private func followSecondary() -> Bool {
        guard consumed < snapshot.count else { return true }
        if resumesMain() { clearSecondary(); return false }
        guard let match = secondaryMatch() else {
            if keepMainTopic(through: snapshot.count) { clearSecondary(); return false }
            return true
        }
        if !isClear(match, from: secondaryOffset), !main.isEmpty,
           main[progress.mainIndex].dropFirst(progress.mainOffset).starts(with: snapshot[consumed...]) {
            // Let this short shared prefix grow on the next partial before either card spends it.
            return true
        }
        if keepMainTopic(through: match.speechEnd) { clearSecondary(); return false }
        consumed = match.speechEnd
        secondaryOffset = match.offset
        secondaryEvidence = match.evidence
        paragraphLead = []
        canReacquire = true
        if match.completed { clearSecondary(); return false }
        if consumed < snapshot.count, resumesMain() { clearSecondary(); return false }
        return true
    }

    private func secondaryMatch() -> CueAlignment.Match? {
        if paragraphLead.isEmpty {
            return align(secondaryTarget, offset: secondaryOffset, evidence: secondaryEvidence)
        }
        // The index may recognize a paragraph before the aligner has a distinctive literal anchor.
        let start = max(consumed, snapshot.count - 320)
        let speech = paragraphLead + snapshot[start...]
        guard var match = paragraphPosition(in: speech), match.speechEnd > paragraphLead.count else { return nil }
        match.speechEnd = start + match.speechEnd - paragraphLead.count
        return match
    }

    private func paragraphPosition(in speech: [Character]) -> CueAlignment.Match? {
        if let match = CueAlignment.match(secondaryTarget, offset: 0, evidence: [], speech: speech,
                                          consumed: 0, canReacquire: true) { return match }
        // Only the selected paragraph can use a unique literal anchor beyond the normal main window.
        let length = min(8, speech.count)
        guard length >= 4, secondaryTarget.count >= length else { return nil }
        let anchor = speech.suffix(length)
        var location: Int?
        for start in 0...(secondaryTarget.count - length) where secondaryTarget[start..<(start + length)].elementsEqual(anchor) {
            if location != nil { return nil }
            location = start
        }
        guard let location = location else { return nil }
        return CueAlignment.match(secondaryTarget, offset: location, evidence: [], speech: speech,
                                  consumed: speech.count - length, canReacquire: false)
    }

    private func keepMainTopic(through end: Int, startingAt lowerBound: Int = 0) -> Bool {
        let start = max(consumed, mainTopicEnd, lowerBound, end - 64)
        guard start < end, sideIndex.matchesMainTopic(String(snapshot[start..<end]), paragraph: progress.mainIndex) else { return false }
        mainTopicEnd = end
        notice = nil
        return true
    }

    @discardableResult
    private func routeUnmatched() -> Bool {
        let start = max(consumed, mainTopicEnd, snapshot.count - 320)
        guard start < snapshot.count else { return false }
        let speech = Array(snapshot[start...])
        // The aligner needs four characters to start. A shorter literal partial is still narration.
        if !main.isEmpty, main[progress.mainIndex].dropFirst(progress.mainOffset).starts(with: speech) { return false }
        if let anchor = nextOpening(), (2..<anchor.count).contains(where: {
            speech.suffix($0).elementsEqual(anchor.prefix($0))
        }) { return false }

        let cue = ["有人问", "观众问", "请问"].compactMap {
            lastOccurrence(Array($0), in: speech)
        }.max { $0.lowerBound < $1.lowerBound }
        var source: SideSource?
        if let cue = cue {
            let phrase = Array(speech[cue.lowerBound...])
            if !main.isEmpty, lastOccurrence(phrase, in: main[progress.mainIndex]) != nil { return false }
            source = sideIndex.match(String(speech[cue.upperBound...]), excludingMain: progress.mainIndex, faqOnly: true)
        }
        if source == nil { source = sideIndex.match(String(speech), excludingMain: progress.mainIndex) }
        guard let source = source else {
            let explicitQuestion = cue.map { speech.count - $0.upperBound >= 4 } ?? false
            let directQuestion = speech.count >= 4 && (speech.last == "吗" || speech.last == "么")
            if explicitQuestion || directQuestion {
                notice = "未找到可靠匹配的原文答案；可选择已有问答，或返回主线。"
            }
            return false
        }
        if keepMainTopic(through: snapshot.count, startingAt: start + (cue?.upperBound ?? 0)) { return true }
        openSecondary(source)
        // A spoken passage can position its own paragraph. A question never positions its answer.
        if case .paragraph = source {
            if let match = paragraphPosition(in: speech) {
                if !match.completed {
                    secondaryOffset = match.offset
                    secondaryEvidence = match.evidence
                }
            } else {
                paragraphLead = Array(speech.suffix(7))
            }
        }
        consumed = snapshot.count
        canReacquire = true
        return true
    }

    private func align(_ target: [Character], offset: Int, evidence: [Character]) -> CueAlignment.Match? {
        CueAlignment.match(target, offset: offset, evidence: evidence, speech: snapshot,
                           consumed: consumed, canReacquire: canReacquire)
    }

    private func nextOpening() -> [Character]? {
        guard canReacquire, secondarySource == nil, mainEvidence.count >= 6,
              progress.mainOffset > 0, main[progress.mainIndex].count - progress.mainOffset <= 12,
              progress.mainIndex + 1 < main.count else { return nil }
        let current = main[progress.mainIndex]
        let next = main[progress.mainIndex + 1]
        var common = 0
        while common < min(current.count, next.count), current[common] == next[common] { common += 1 }
        // Repeated generic openings alone cannot discard the unread unique ending.
        let length = max(8, common + 6)
        guard length <= min(48, next.count) else { return nil }
        let anchor = Array(next.prefix(length))
        return lastOccurrence(anchor, in: current) == nil ? anchor : nil
    }

    /// A missed tail may hand off only to the immediate next card's distinctive literal opening.
    private func reanchorNext() -> Bool {
        guard let anchor = nextOpening(), consumed + anchor.count <= snapshot.count else { return false }
        let length = anchor.count
        let upper = min(snapshot.count - length, consumed + 320)
        for start in consumed...upper where snapshot[start..<(start + length)].elementsEqual(anchor) {
            advanceMain()
            consumed = start
            return true
        }
        return false
    }
}
