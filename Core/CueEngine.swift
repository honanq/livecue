import Foundation

/// Synchronous, deterministic state machine. Call on one executor (the UI uses MainActor).
public final class CueEngine {
    public let document: ScriptDocument
    public private(set) var progress: CueProgress
    public private(set) var displayedSecondaryOffset = 0
    public var secondaryOffset: Int { secondarySource == nil ? 0 : displayedSecondaryOffset }
    public private(set) var notice: String?
    public private(set) var jumpSuggestion: JumpSuggestion?

    private let speechIndex: MainSpeechIndex?
    private var matchingSuspended = false
    // Showing the next paragraph at offset zero is not evidence that it was spoken.
    private var lastFinishedParagraph: Int?
    private var commandFloor = 0
    private var retractedCommandFloor = 0

    public var activeAnswerID: UUID? {
        if case let .faq(id)? = secondarySource { return id }
        return nil
    }

    public var secondaryCard: CueCard? { secondarySource == nil ? nil : displayedSecondaryCard }

    /// Last selected source, including its parked state after returning to the main card.
    public var displayedSecondaryCard: CueCard? {
        switch displayedSource {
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
    private let sideIndex: SideCueIndex?
    private var displayedSource: SideSource?
    private var readingSecondary = false
    private var secondarySource: SideSource? { readingSecondary ? displayedSource : nil }
    private var locatingSecondary = false
    private var tappedSecondaryStart = false
    private var locatingMain = false
    private var mainAnchors: AnchorIndex?
    private var secondaryAnchors: AnchorIndex?
    private var questionMarkEnd = 0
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
    // Keep the longest partial through a rollback so restoring a previously heard alias is silent.
    private var keywordSnapshot: [Character] = []
    private var keywordFence = 0
    private var keywordSelected = false
    private var keywordEchoEnd = 0
    // Retain the confirmed prefix across an ASR rollback and its subsequent restoration.
    private var retracted: ArraySlice<Character> = []
    private var canReacquire = true

    public init(document: ScriptDocument, progress: CueProgress = CueProgress(), singleCard: Bool = false) {
        self.document = document
        let rawParagraphs = document.paragraphs
        let normalized = rawParagraphs.map { Array(CueText.normalized($0)) }
        paragraphs = rawParagraphs
        main = normalized
        speechIndex = singleCard ? MainSpeechIndex(normalized) : nil
        sideIndex = singleCard ? nil : SideCueIndex(document: document, paragraphs: rawParagraphs)
        questions = singleCard ? [:] : Dictionary(document.questions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let index = min(max(0, progress.mainIndex), max(0, normalized.count - 1))
        let length = normalized.isEmpty ? 0 : normalized[index].count
        let lastPosition = singleCard && progress.mainOffset == length ? length : max(0, length - 1)
        let savedOffset = min(max(0, progress.mainOffset), lastPosition)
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
            var card = mainCard(at: index, cycle: cycle)
            if cycle == Int.max, cards.contains(where: { $0.id == card.id }) {
                // The lap counter is saturated, but each visible repetition still needs a distinct ID.
                card = CueCard(id: "\(card.id)-\(cards.count)", text: card.text, isAnswer: false)
            }
            cards.append(card)
            index += 1
            if index == paragraphs.count { index = 0; cycle = increment(cycle) }
        }
        return cards
    }

    private func mainCard(at index: Int, cycle: Int) -> CueCard {
        CueCard(id: "main-\(document.id)-\(cycle)-\(index)", text: paragraphs[index], isAnswer: false)
    }

    /// One copy of every original paragraph in document order, independent of the rolling follow deck.
    public func mainBrowseCards() -> [CueCard] {
        paragraphs.indices.map { mainCard(at: $0, cycle: progress.cycle) }
    }

    /// Select a paragraph from the complete current script, including ones before the bookmark.
    @discardableResult
    public func seekMainParagraph(at index: Int, cardID: String, offset: Int) -> Bool {
        guard main.indices.contains(index), main[index].indices.contains(offset),
              mainCard(at: index, cycle: progress.cycle).id == cardID else { return false }
        selectMain(index: index, cycle: progress.cycle, offset: offset)
        return true
    }

    private func selectMain(index: Int, cycle: Int, offset: Int) {
        clearSecondary()
        if index != progress.mainIndex { mainAnchors = nil }
        progress = CueProgress(mainIndex: index, mainOffset: offset, cycle: cycle)
        mainEvidence = Array(main[index][max(0, offset - 6)..<offset])
        locatingMain = false
        notice = nil
        fence()
    }

    /// Select the first unread character of a displayed card, not just its viewport.
    @discardableResult
    public func seek(cardID: String, offset: Int) -> Bool {
        if displayedSecondaryCard?.id == cardID, let source = displayedSource {
            guard secondaryTarget.indices.contains(offset) else { return false }
            openSecondary(source)
            displayedSecondaryOffset = offset
            secondaryEvidence = Array(secondaryTarget[max(0, offset - 6)..<offset])
            locatingSecondary = false
            tappedSecondaryStart = true
        } else {
            // Use the deck's IDs: the same paragraph may appear in more than one loop.
            guard let slot = mainCards(count: 5).firstIndex(where: { $0.id == cardID }) else { return false }
            let position = progress.mainIndex + slot
            let index = position % main.count
            guard main[index].indices.contains(offset) else { return false }
            let laps = position / main.count
            let cycle = progress.cycle + min(laps, Int.max - progress.cycle)
            selectMain(index: index, cycle: cycle, offset: offset)
            return true
        }
        notice = nil
        fence() // The cumulative transcription before the tap is not a new reading of this position.
        return true
    }

    public func next() {
        if secondarySource != nil { clearSecondary() }
        else { advanceMain() }
        notice = nil
        fence()
    }

    public func previous() {
        clearSecondary()
        locatingMain = false
        mainAnchors = nil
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
        locatingMain = false
        mainAnchors = nil
        notice = nil
        fence()
    }

    public func answer(_ id: UUID) {
        guard sideIndex != nil else { return }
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
        guard let sideIndex = sideIndex else { return }
        if case let .faq(id)? = sideIndex.match(question, excludingMain: progress.mainIndex, faqOnly: true) {
            answer(id)
        } else {
            notice = "未找到可靠匹配的原文答案；可选择已有问答，或返回主线。"
            fence()
        }
    }

    public func clearNotice() { notice = nil }

    /// Keep accepting recognizer snapshots while a manual viewer owns the screen.
    public func setMatchingSuspended(_ value: Bool) {
        guard speechIndex != nil, matchingSuspended != value else { return }
        matchingSuspended = value
        fence()
    }

    public func dismissJump() {
        guard jumpSuggestion != nil else { return }
        fence()
    }

    @discardableResult
    public func confirmJump(_ suggestion: JumpSuggestion) -> Bool {
        guard !matchingSuspended, let latest = jumpSuggestion, latest.id == suggestion.id else { return false }
        selectMain(index: latest.paragraphIndex, cycle: progress.cycle, offset: latest.offset)
        return true
    }

    public func ingest(_ transcript: String, segmentID: UUID) {
        let incoming = Array(CueText.normalized(transcript))
        // Empty renewal callbacks must not retire an active recognizer or move progress.
        guard !incoming.isEmpty else { return }
        var previousProposal: JumpSuggestion?
        if segment != segmentID {
            guard !retiredSegments.contains(segmentID) else { return }
            previousProposal = jumpSuggestion
            jumpSuggestion = nil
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
                commandFloor = 0
                keywordSnapshot = []
                keywordFence = 0
                keywordEchoEnd = 0
            }
        }
        guard incoming != snapshot else { return }
        if incoming.count < consumed, snapshot.starts(with: incoming), consumed > retracted.count {
            retracted = snapshot.prefix(consumed)
            retractedCommandFloor = commandFloor
        }
        var restored = 0
        if !retracted.isEmpty {
            if retracted.starts(with: incoming) { restored = incoming.count }
            else if incoming.starts(with: retracted) { restored = retracted.count; retracted = [] }
            else { retracted = [] }
        }
        let previousEnd = consumed
        consumed = max(restored, remap(consumed, from: snapshot, to: incoming))
        if jumpSuggestion != nil, previousEnd > 0 {
            // A revision that retracts the evidence also retracts its button.
            let length = min(6, previousEnd)
            if consumed < length || !incoming[(consumed - length)..<consumed].elementsEqual(snapshot[(previousEnd - length)..<previousEnd]) {
                jumpSuggestion = nil
            }
        }
        let oldControl = max(restored, remap(controlFrontier, from: snapshot, to: incoming))
        var hits: [SideCueIndex.KeywordHit] = []
        if let sideIndex = sideIndex {
            mainTopicEnd = remap(mainTopicEnd, from: snapshot, to: incoming)
            hits = freshKeywords(in: incoming, index: sideIndex)
            keywordEchoEnd = remap(keywordEchoEnd, from: snapshot, to: incoming)
            questionMarkEnd = transcript.lastIndex(where: { $0 == "？" || $0 == "?" }).map {
                CueText.normalized(String(transcript[...$0])).count
            } ?? 0
        } else {
            commandFloor = max(min(restored, retractedCommandFloor), remap(commandFloor, from: snapshot, to: incoming))
        }
        snapshot = incoming
        controlFrontier = incoming.count
        if matchingSuspended { fence(); return }

        let restartWords = Array("从头再讲一遍")
        let commandStart = max(commandFloor, oldControl - restartWords.count + 1)
        if lastOccurrence(restartWords, in: incoming, from: commandStart) != nil {
            restart()
            return
        }
        if let speechIndex = speechIndex {
            followSingleCard(speechIndex, previousProposal: previousProposal)
            return
        }

        for hit in hits {
            guard let id = hit.id else { continue }
            if activeAnswerID != id {
                if !readingSecondary { confirmMainPrefix(through: hit.range.upperBound) }
                openSecondary(.faq(id))
                keywordSelected = true
                consumed = hit.range.upperBound
                canReacquire = true
            } else if !keywordSelected, !tappedSecondaryStart,
                      secondaryMatch(through: hit.range.upperBound)?.speechEnd != hit.range.upperBound {
                // A growing topic can already have opened this FAQ before its configured alias was complete.
                keywordSelected = true
            }
            // The alias may also be printed in both scripts. Its echo cannot locate the main reader.
            keywordEchoEnd = hit.range.upperBound
        }
        // Only newly spoken words beyond the trigger can continue either script. This also handles
        // an ASR packet containing the entire keyword followed by a separately identifiable main line.
        var returned: CueAlignment.Match?
        if readingSecondary {
            returned = followSecondary()
            if readingSecondary { return }
        }
        // Only the current and two following main cards can advance in one callback.
        for _ in 0..<3 {
            let located = returned ?? (locatingMain ? mainReturn()?.match : nil)
            returned = nil
            guard let match = located ?? mainMatch() else {
                if reanchorNext() { continue }
                routeUnmatched()
                return
            }
            if located == nil, !isClear(match, from: progress.mainOffset), !isAdjacent(match, from: progress.mainOffset) {
                if reanchorNext() { continue }
                if routeUnmatched() || !match.completed { return }
            }
            consumed = match.speechEnd
            locatingMain = false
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

    private func followSingleCard(_ index: MainSpeechIndex, previousProposal: JumpSuggestion?) {
        guard !main.isEmpty else { return }
        var pending = jumpSuggestion ?? previousProposal
        for _ in 0..<3 {
            guard consumed < snapshot.count else { return }
            let current = progress.mainIndex
            // A confirmed proposal can point exactly to the end of a paragraph. Its successor
            // becomes current when the reader actually begins it, including across the last page.
            let atEnd = !main[current].isEmpty && progress.mainOffset == main[current].count
            let forward = atEnd ? (current + 1) % main.count : current
            let offset = atEnd ? 0 : progress.mainOffset
            let hit = index.locate(in: snapshot, from: consumed, current: current)
            let cursor = index.continuation(in: forward, offset: offset, evidence: atEnd ? [] : mainEvidence,
                                            speech: snapshot, from: consumed)
            if hit == nil, let proposal = pending {
                let target = main[proposal.paragraphIndex]
                let evidence = Array(target[max(0, proposal.offset - 6)..<proposal.offset])
                if let next = index.continuation(in: proposal.paragraphIndex, offset: proposal.offset, evidence: evidence,
                                                  speech: snapshot, from: consumed),
                   isClear(next, from: proposal.offset) || isAdjacent(next, from: proposal.offset) ||
                    (next.offset == proposal.offset + 1 && next.speechEnd == consumed + 1),
                   next.speechEnd >= (cursor?.speechEnd ?? consumed) {
                    // Equally plausible words on both passages must not move an unconfirmed bookmark.
                    offerJump(to: proposal.paragraphIndex, match: next)
                    return
                }
            }
            var paragraph = current
            let match: CueAlignment.Match
            if let cursor = cursor, isClear(cursor, from: offset) || isAdjacent(cursor, from: offset),
               hit?.prefersContinuation(cursor, in: forward, from: offset) ?? true {
                if atEnd { advanceMain() }
                paragraph = forward
                match = cursor
            } else if let hit = hit {
                paragraph = hit.paragraph
                match = hit.match
            } else {
                if pending != nil, snapshot.count - consumed >= MainSpeechIndex.unmatchedTailLimit { jumpSuggestion = nil }
                return
            }

            let window = MainSpeechIndex.automaticWindow(around: progress.mainIndex)
            let skipsUnread = lastFinishedParagraph == (current + main.count - 1) % main.count &&
                offset == 0 && paragraph == current + 1
            guard window.contains(paragraph), !skipsUnread else {
                offerJump(to: paragraph, match: match)
                return
            }
            pending = nil
            jumpSuggestion = nil
            lastFinishedParagraph = nil
            progress.mainIndex = paragraph
            progress.mainOffset = match.offset
            mainEvidence = match.evidence
            consumed = match.speechEnd
            notice = nil
            if match.completed {
                let cycle = progress.cycle
                lastFinishedParagraph = paragraph
                advanceMain()
                if progress.cycle != cycle || progress.cycle == Int.max {
                    consumed = snapshot.count
                    return
                }
            }
        }
        consumed = snapshot.count
    }

    private func offerJump(to paragraph: Int, match: CueAlignment.Match) {
        consumed = match.speechEnd
        guard snapshot.count - consumed < MainSpeechIndex.unmatchedTailLimit else { jumpSuggestion = nil; return }
        let old = jumpSuggestion.flatMap { $0.paragraphIndex == paragraph ? $0 : nil }
        jumpSuggestion = JumpSuggestion(paragraphIndex: paragraph, offset: match.offset,
            preview: old?.preview ?? String(paragraphs[paragraph].prefix(48)), id: old?.id ?? UUID().uuidString)
    }

    private func freshKeywords(in incoming: [Character], index sideIndex: SideCueIndex) -> [SideCueIndex.KeywordHit] {
        let old = keywordSnapshot
        guard !old.starts(with: incoming) else { return [] }
        var prefix = 0
        while prefix < min(old.count, incoming.count), old[prefix] == incoming[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < min(old.count, incoming.count) - prefix,
              old[old.count - 1 - suffix] == incoming[incoming.count - 1 - suffix] { suffix += 1 }
        keywordFence = remap(keywordFence, from: old, to: incoming)
        keywordSnapshot = incoming
        let changed = prefix..<(incoming.count - suffix)
        // A rewritten historical prefix is not new speech. The live tail may itself be corrected into an alias.
        let oldFrontier = remap(old.count, from: old, to: incoming)
        var frontier = min(oldFrontier, old.count)
        if old.count - prefix <= 12, suffix <= 6, oldFrontier == incoming.count {
            frontier = max(prefix, min(consumed, incoming.count - 1))
        } else if oldFrontier < incoming.count {
            frontier = oldFrontier
        }
        return sideIndex.keywordHits(in: incoming, changed: changed, after: frontier, floor: keywordFence)
    }

    private func confirmMainPrefix(through end: Int) {
        guard !main.isEmpty, consumed < end else { return }
        let speech = Array(snapshot[..<end])
        for _ in 0..<3 {
            let offset = progress.mainOffset
            guard let match = CueAlignment.match(main[progress.mainIndex], offset: offset, evidence: mainEvidence,
                    speech: speech, consumed: consumed, canReacquire: canReacquire),
                  isClear(match, from: offset) || isAdjacent(match, from: offset) ||
                    (match.offset == offset + 1 && match.speechEnd == consumed + 1 && match.speechEnd == end && !mainEvidence.isEmpty) else { return }
            consumed = match.speechEnd
            progress.mainOffset = match.offset
            mainEvidence = match.evidence
            guard match.completed else { return }
            let cycle = progress.cycle
            advanceMain()
            if progress.cycle != cycle { return }
        }
    }

    private func openSecondary(_ source: SideSource) {
        keywordSelected = false
        if displayedSource != source {
            switch source {
            case let .paragraph(index): secondaryTarget = main[index]
            case let .faq(id):
                guard let entry = questions[id] else { return }
                secondaryTarget = Array(CueText.normalized(entry.answer))
            }
            displayedSource = source
            displayedSecondaryOffset = 0
            secondaryEvidence = []
            secondaryAnchors = nil
        } else if displayedSecondaryOffset == secondaryTarget.count {
            displayedSecondaryOffset = 0
            secondaryEvidence = []
        }
        tappedSecondaryStart = false
        locatingSecondary = true
        readingSecondary = true
        locatingMain = false
        paragraphLead = []
        notice = nil
    }

    private func clearSecondary() {
        tappedSecondaryStart = false
        if readingSecondary { locatingMain = true }
        readingSecondary = false
        paragraphLead = []
    }

    private func recordSecondary(_ match: CueAlignment.Match) {
        locatingSecondary = false
        consumed = match.speechEnd
        displayedSecondaryOffset = match.offset
        secondaryEvidence = match.evidence
        paragraphLead = []
        canReacquire = true
        if match.completed { clearSecondary() }
    }

    private func increment(_ value: Int) -> Int { value == Int.max ? value : value + 1 }

    private func advanceMain() {
        locatingMain = false
        mainAnchors = nil
        guard !main.isEmpty else { return }
        progress.mainOffset = 0
        mainEvidence = []
        if progress.mainIndex + 1 < main.count { progress.mainIndex += 1 }
        else { progress.mainIndex = 0; progress.cycle = increment(progress.cycle) }
    }

    private func fence() {
        if speechIndex != nil {
            jumpSuggestion = nil
            lastFinishedParagraph = nil
            commandFloor = snapshot.count
            retractedCommandFloor = retracted.count
        }
        consumed = snapshot.count
        controlFrontier = snapshot.count
        // A tap also fences partial aliases and any temporarily retracted speech.
        keywordFence = keywordSnapshot.count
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

    private func lastOccurrence(_ needle: [Character], in text: [Character], from lower: Int = 0) -> Range<Int>? {
        guard !needle.isEmpty, text.count - lower >= needle.count else { return nil }
        for start in stride(from: text.count - needle.count, through: lower, by: -1) {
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

    private struct Located {
        var start: Int
        var match: CueAlignment.Match
    }

    /// Index just the selected source. A repeated seed needs enough surrounding literal speech
    /// to identify a single position. Both indices count normalized Characters.
    private struct AnchorIndex {
        let target: [Character]
        private var ends: [ArraySlice<Character>: [Int]] = [:]

        init(_ target: [Character]) {
            self.target = target
            guard target.count >= 4 else { return }
            for end in 4...target.count {
                ends[target[(end - 4)..<end], default: []].append(end)
            }
        }

        func locate(_ speech: [Character], from lower: Int, minimum: Int) -> Located? {
            let from = max(lower, speech.count - 320)
            guard speech.count - from >= minimum else { return nil }
            for end in stride(from: speech.count, through: from + minimum, by: -1) {
                guard let candidates = ends[speech[(end - 4)..<end]], candidates.count <= 128 else { continue }
                var best = 0
                var position: Int?
                for candidate in candidates {
                    var length = 4
                    while length < min(candidate, end - from), target[candidate - length - 1] == speech[end - length - 1] {
                        length += 1
                    }
                    if length > best { best = length; position = candidate }
                    else if length == best { position = nil }
                }
                guard best >= minimum, let offset = position else { continue }
                let evidence = Array(speech[(end - min(best, 6))..<end])
                let exact = CueAlignment.Match(offset: offset, speechEnd: end, completed: offset == target.count,
                                               evidence: evidence)
                let rest = CueAlignment.match(target, offset: offset, evidence: evidence, speech: speech,
                                              consumed: end, canReacquire: false)
                return Located(start: end - best, match: rest ?? exact)
            }
            return nil
        }
    }

    private func mainReturn() -> Located? {
        guard !main.isEmpty, consumed < snapshot.count else { return nil }
        let target = main[progress.mainIndex]
        let returnFloor = max(consumed, keywordEchoEnd)
        if mainAnchors == nil { mainAnchors = AnchorIndex(target) }
        let exact = mainAnchors?.locate(snapshot, from: returnFloor, minimum: 6)
        let offset = progress.mainOffset
        guard let near = CueAlignment.match(target, offset: offset, evidence: mainEvidence, speech: snapshot,
                                            consumed: returnFloor, canReacquire: false) else { return exact }
        if let exact = exact, exact.match.speechEnd >= near.speechEnd { return exact }
        let next = (progress.mainIndex + 1) % main.count
        let opening = main[next].prefix(4)
        let followedByNext = opening.count == 4 && snapshot[near.speechEnd...].starts(with: opening)
        let adjacentEnd = near.offset - offset >= 2 && isAdjacent(near, from: offset)
        guard isClear(near, from: offset) || (near.completed && (adjacentEnd || followedByNext)) else { return exact }
        return Located(start: max(consumed, near.speechEnd - (near.offset - offset)), match: near)
    }

    private func followSecondary() -> CueAlignment.Match? {
        guard consumed < snapshot.count else { return nil }
        if tappedSecondaryStart {
            // An explicit tap chooses this occurrence for the first fresh phrase, even if main has it too.
            let start = secondaryTarget.dropFirst(displayedSecondaryOffset).prefix(4)
            let fresh = snapshot[consumed...]
            if fresh.count < start.count, start.starts(with: fresh) { return nil }
            tappedSecondaryStart = false
            if fresh.starts(with: start), let hit = secondaryMatch(through: snapshot.count) {
                recordSecondary(hit)
                if !readingSecondary || consumed == snapshot.count { return nil }
            }
        }
        if let main = mainReturn() {
            // One callback can contain the end of an answer and a different main sentence.
            if let prefix = secondaryMatch(through: main.start) { recordSecondary(prefix) }
            clearSecondary()
            return main.match
        }
        if let match = secondaryMatch(through: snapshot.count) {
            if !isClear(match, from: secondaryOffset), !main.isEmpty,
               main[progress.mainIndex].dropFirst(progress.mainOffset).starts(with: snapshot[consumed...]) {
                return nil
            }
            if keepMainTopic(through: match.speechEnd) {
                clearSecondary()
                return nil
            }
            if match.speechEnd < snapshot.count, questionMarkEnd > consumed, routeUnmatched() { return nil }
            if !isClear(match, from: secondaryOffset), !isAdjacent(match, from: secondaryOffset),
               routeUnmatched() { return nil }
            recordSecondary(match)
        }
        if keepMainTopic(through: snapshot.count) {
            clearSecondary()
        } else if readingSecondary && consumed < snapshot.count {
            // One partial can finish a phrase on card two and start an unrelated topic on the same card.
            routeUnmatched()
        }
        return nil
    }

    private func secondaryMatch(through end: Int) -> CueAlignment.Match? {
        guard consumed < end else { return nil }
        let start = max(consumed, end - 320)
        let speech = paragraphLead + snapshot[start..<end]
        let minimum = paragraphLead.isEmpty ? 6 : 4
        var result = CueAlignment.match(secondaryTarget, offset: displayedSecondaryOffset, evidence: secondaryEvidence,
                                        speech: speech, consumed: 0, canReacquire: canReacquire)
        if !paragraphLead.isEmpty || locatingSecondary {
            if let literal = secondaryPosition(in: speech, minimum: minimum),
               literal.speechEnd >= (result?.speechEnd ?? 0) { result = literal }
        }
        guard var match = result, match.speechEnd > paragraphLead.count else { return nil }
        match.speechEnd = start + match.speechEnd - paragraphLead.count
        return match
    }

    private func secondaryPosition(in speech: [Character], minimum: Int) -> CueAlignment.Match? {
        if secondaryAnchors == nil { secondaryAnchors = AnchorIndex(secondaryTarget) }
        return secondaryAnchors?.locate(speech, from: 0, minimum: minimum)?.match
    }

    private func keepMainTopic(through end: Int, startingAt lowerBound: Int = 0) -> Bool {
        guard !(readingSecondary && keywordSelected) else { return false }
        let start = max(consumed, mainTopicEnd, lowerBound, end - 64)
        guard let sideIndex = sideIndex, start < end,
              sideIndex.matchesMainTopic(String(snapshot[start..<end]), paragraph: progress.mainIndex) else { return false }
        mainTopicEnd = end
        notice = nil
        return true
    }

    @discardableResult
    private func routeUnmatched(startingAt lowerBound: Int = 0) -> Bool {
        let start = max(consumed, mainTopicEnd, lowerBound, snapshot.count - 320)
        guard let sideIndex = sideIndex, start < snapshot.count else { return false }
        let speech = Array(snapshot[start...])
        // The aligner needs four characters to start. A shorter literal partial is still narration.
        if !main.isEmpty, main[progress.mainIndex].dropFirst(progress.mainOffset).starts(with: speech) { return false }
        if let anchor = nextOpening(), (2..<anchor.count).contains(where: {
            speech.suffix($0).elementsEqual(anchor.prefix($0))
        }) { return false }

        let cue = ["有人问", "观众问", "请问"].compactMap {
            lastOccurrence(Array($0), in: speech)
        }.max { $0.lowerBound < $1.lowerBound }
        let markedEnd: Int?
        if questionMarkEnd > start { markedEnd = questionMarkEnd - start }
        else { markedEnd = speech.firstIndex(where: { $0 == "吗" || $0 == "呢" }).map { $0 + 1 } }
        let query = Array(speech.prefix(markedEnd ?? speech.count))
        let spoken = String(speech)
        let topic = ["说一下", "聊一下", "讲一下", "谈一下", "介绍一下", "聊聊", "讲讲", "谈谈", "说说"].contains { spoken.hasPrefix($0) }
        let active = secondarySource
        let bodySource = active != nil && cue == nil && markedEnd == nil && !topic ? sideIndex.spokenSource(spoken) : nil
        var source: SideSource?
        if let cue = cue, cue.upperBound <= query.count {
            let phrase = Array(query[cue.lowerBound...])
            if !main.isEmpty, lastOccurrence(phrase, in: main[progress.mainIndex]) != nil { return false }
            source = sideIndex.match(String(query[cue.upperBound...]), excludingMain: progress.mainIndex, faqOnly: true)
        }
        if source == nil { source = bodySource ?? sideIndex.match(String(query), excludingMain: progress.mainIndex, whileReading: active) }
        if source == nil || source == active, let end = markedEnd, end < speech.count,
           routeUnmatched(startingAt: start + end) { return true }
        let questionEnd = source.flatMap { normalizedQuestion(for: $0) }.flatMap { lastOccurrence($0, in: query)?.upperBound }
        let parked = active == nil && displayedSource != nil && displayedSource != .paragraph(progress.mainIndex) &&
            displayedSecondaryOffset < secondaryTarget.count
        if source != nil || parked {
            if keepMainTopic(through: start + query.count, startingAt: start + (cue?.upperBound ?? 0)) {
                if active != nil { clearSecondary() }
                return true
            }
        }
        if let active = active {
            guard let candidate = source, candidate != active,
                  candidate != .paragraph(progress.mainIndex) else { return false }
            // A keyword in the current script is not by itself evidence of a new topic.
            if bodySource == nil, lastOccurrence(query, in: secondaryTarget) != nil { return false }
        }
        if parked, cue == nil, markedEnd == nil, !topic, let previous = displayedSource,
           let match = secondaryPosition(in: speech, minimum: 6),
           questionEnd == nil {
            openSecondary(previous)
            var placed = match
            placed.speechEnd += start
            recordSecondary(placed)
            return true
        }
        guard let source = source else {
            let explicitQuestion = cue.map { speech.count - $0.upperBound >= 4 } ?? false
            let directQuestion = speech.count >= 4 && (speech.last == "吗" || speech.last == "么")
            if explicitQuestion || directQuestion {
                notice = "未找到可靠匹配的原文答案；可选择已有问答，或返回主线。"
            }
            return false
        }
        let retained = displayedSource == source
        if retained, displayedSecondaryOffset == secondaryTarget.count, !topic,
           markedEnd == nil, questionEnd == nil, let old = secondaryPosition(in: speech, minimum: 6), old.completed {
            consumed = start + old.speechEnd
            return true
        }
        openSecondary(source)
        canReacquire = true
        switch source {
        case .paragraph:
            consumed = start
            if !topic, let match = secondaryPosition(in: speech, minimum: retained ? 6 : 4) {
                var placed = match
                placed.speechEnd += start
                recordSecondary(placed)
            } else {
                consumed = snapshot.count
                if !topic { paragraphLead = Array(speech.suffix(7)) }
            }
        case .faq:
            // A directly spoken answer has a reading position. A spoken question selects the answer at its start.
            consumed = bodySource == source && questionEnd == nil ? start : start + (markedEnd ?? questionEnd ?? speech.count)
            if let match = secondaryMatch(through: snapshot.count) { recordSecondary(match) }
        }
        return true
    }

    private func normalizedQuestion(for source: SideSource) -> [Character]? {
        guard case let .faq(id) = source, let entry = questions[id] else { return nil }
        return Array(CueText.normalized(entry.question))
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
