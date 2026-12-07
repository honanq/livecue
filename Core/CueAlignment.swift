import Foundation

/// Matching-only, bounded character alignment. Source/display text and its offsets stay intact.
enum CueAlignment {
    struct Match {
        var offset: Int
        var speechEnd: Int
        var completed: Bool
        var evidence: [Character]
    }

    private struct Cell {
        var cost: Int
        var matches: Int
        var start: Int
        var tailErrors: Int
        var context: Int
        var deletions: Int
        var operation: Int // 1 match, 2 substitution, 3 deletion, 4 insertion
        var previous: Int
    }

    static func match(_ target: [Character], offset: Int, evidence: [Character],
                      speech: [Character], consumed: Int, canReacquire: Bool) -> Match? {
        guard offset < target.count, consumed < speech.count else { return nil }
        let from = max(consumed, speech.count - 320)
        var best = window(target, offset: offset, evidence: evidence, speech: speech, from: from)
        // Prefer a continuous alignment. Reacquire only if a nearby distinct phrase is actually spoken.
        if best == nil, canReacquire, target.count - offset >= 9 {
            let limit = min(target.count - 8, offset + 96)
            let speechLimit = speech.count - 8
            if offset + 1 <= limit, from <= speechLimit {
                outer: for start in (offset + 1)...limit {
                    let anchor = target[start..<(start + 8)]
                    guard let index = (from...speechLimit).first(where: { speech[$0..<($0 + 8)].elementsEqual(anchor) }) else { continue }
                    guard !(0...(target.count - 8)).contains(where: { $0 != start && target[$0..<($0 + 8)].elementsEqual(anchor) }) else { continue }
                    if let found = window(target, offset: start, evidence: [], speech: speech, from: index), found.offset >= start + 8 {
                        best = found
                        break outer
                    }
                }
            }
        }
        return best
    }

    private static func window(_ target: [Character], offset: Int, evidence: [Character],
                               speech: [Character], from: Int) -> Match? {
        let rows = min(160, target.count - offset)
        let columns = min(320, speech.count - from)
        guard rows > 0, columns > 0 else { return nil }
        let width = columns + 1
        let targetNumbers = CueSpokenNumber.runs(target)
        let speechNumbers = CueSpokenNumber.runs(speech)
        var cells = [Cell?](repeating: nil, count: (rows + 1) * width)
        var initialErrors = 0
        let context = Array(evidence.suffix(min(offset, 6)))
        for (index, character) in context.enumerated() {
            initialErrors = ((initialErrors << 1) | (character == target[offset - context.count + index] ? 0 : 1)) & 63
        }
        let confirmed = context.count - initialErrors.nonzeroBitCount
        for column in 0...columns {
            cells[column] = Cell(cost: 0, matches: 0, start: column, tailErrors: initialErrors,
                                 context: context.count, deletions: 0, operation: 0, previous: -1)
        }
        // If ASR omits the first syllable or two, the path still needs corroboration
        // from later spoken characters before it can be selected as reading progress.
        for skipped in 1...min(2, rows) {
            let previous = (skipped - 1) * width
            let prior = cells[previous]!
            cells[skipped * width] = Cell(cost: skipped, matches: 0, start: 0,
                tailErrors: ((prior.tailErrors << 1) | 1) & 63,
                context: min(6, prior.context + 1), deletions: skipped,
                operation: 3, previous: previous)
        }
        var bestIndex: Int?
        var bestCompleted = false
        search: for row in 1...rows {
            for column in 1...columns {
                let index = row * width + column
                let equal = target[offset + row - 1] == speech[from + column - 1]
                var best: Cell?
                func consider(_ previous: Int, operation: Int, length: Int = 1) {
                    guard var cell = cells[previous] else { return }
                    if operation == 3, cell.matches == 0, context.isEmpty { return }
                    cell.cost += operation == 1 || operation == 5 ? 0 : 1
                    // The final acceptance ratio below scales with supporting source characters.
                    // Cap the path cost separately to bound unrelated speech in long partial results.
                    guard cell.cost <= 16 else { return }
                    if operation != 4 {
                        cell.tailErrors = ((cell.tailErrors << length) | (operation == 1 || operation == 5 ? 0 : 1)) & 63
                        cell.context = min(6, cell.context + length)
                    }
                    if operation == 1 || operation == 5 { cell.matches += length }
                    if operation == 3 { cell.deletions += 1 }
                    cell.operation = operation
                    cell.previous = previous
                    if best == nil || cell.cost < best!.cost ||
                        (cell.cost == best!.cost && cell.matches > best!.matches) ||
                        (cell.cost == best!.cost && cell.matches == best!.matches && cell.start < best!.start) {
                        best = cell
                    }
                }
                consider((row - 1) * width + column - 1, operation: equal ? 1 : 2)
                consider((row - 1) * width + column, operation: 3)
                consider(row * width + column - 1, operation: 4)
                if let lhs = targetNumbers[offset + row], let rhs = speechNumbers[from + column],
                   lhs.value == rhs.value, lhs.start >= offset, rhs.start >= from {
                    consider((lhs.start - offset) * width + rhs.start - from,
                             operation: 5, length: offset + row - lhs.start)
                }
                cells[index] = best
                guard let cell = best else { continue }
                // Credit the previous partial only when the new path continues at its boundary.
                let carried = cell.start == 0 ? confirmed : 0
                guard cell.cost <= max(1, (row + carried) / 3) else { continue }
                let literal = cell.operation == 1 || cell.operation == 5
                let terminal = offset + row == target.count
                var completed = false
                if terminal {
                    let tail = min(6, target.count)
                    let tailErrors = cell.tailErrors & ((1 << tail) - 1)
                    let supported = cell.matches + carried >= 7
                    let allowance = literal && supported && tail >= 6 ? 2 : (tail >= 6 ? 1 : 0)
                    guard cell.context >= tail, tailErrors.nonzeroBitCount <= allowance else { continue }
                    // A trailing deletion alone cannot turn a card. One spoken replacement at the end
                    // can, when the preceding three source characters and the rest of the passage agree.
                    let supportedEnding = (supported || carried == 6) && (tailErrors & 15) == 1 && cell.deletions == 0
                    completed = literal || (cell.operation == 2 && (supportedEnding ||
                        homophones(target[offset + row - 1], speech[from + column - 1])))
                }
                guard literal || completed else { continue }
                if terminal && !completed { continue }
                if cell.cost == 0 {
                    guard cell.matches >= (context.isEmpty ? min(4, target.count - offset) : 1) else { continue }
                } else {
                    // New speech must itself corroborate the position. Prior context gives short
                    // rolling ASR updates some latitude without allowing a skipped word to finish it.
                    let freshNeeded = carried >= 3 ? (cell.deletions == 0 ? 3 : 4) : 5
                    let localAgreement = cell.matches >= freshNeeded && cell.matches + carried >= 6
                    let confirmedTail = completed && carried >= 4 && cell.cost <= 2 && cell.deletions == 0
                    guard localAgreement || confirmedTail else { continue }
                }
                if let previous = bestIndex {
                    let oldRow = previous / width
                    let old = cells[previous]!
                    if row < oldRow || (row == oldRow && (cell.cost > old.cost ||
                        (cell.cost == old.cost && column >= previous % width))) { continue }
                }
                bestIndex = index
                bestCompleted = completed
                // Every available speech character has matched contiguously at the cursor.
                // A longer result can only invent omissions (e.g. the next sentence repeats 出口).
                if cell.cost == 0, cell.start == 0, from + column == speech.count { break search }
            }
        }
        guard let index = bestIndex else { return nil }
        var trace = index
        var aligned: [Character] = []
        while trace >= width, let cell = cells[trace] {
            if cell.operation == 1 || cell.operation == 2 { aligned.append(speech[from + trace % width - 1]) }
            if cell.operation == 3 { aligned.append("\0") }
            if cell.operation == 5 {
                let lower = offset + cell.previous / width
                let upper = offset + trace / width
                aligned.append(contentsOf: target[lower..<upper].reversed())
            }
            trace = cell.previous
        }
        return Match(offset: offset + index / width, speechEnd: from + index % width,
                     completed: bestCompleted, evidence: Array((evidence + aligned.reversed()).suffix(6)))
    }

    private static func homophones(_ lhs: Character, _ rhs: Character) -> Bool {
        func pronunciation(_ character: Character) -> String? {
            let text = String(character)
            guard let scalar = text.unicodeScalars.first, text.unicodeScalars.count == 1,
                  (0x3400...0x9FFF).contains(Int(scalar.value)),
                  let latin = text.applyingTransform(.mandarinToLatin, reverse: false), latin != text else { return nil }
            return latin.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        }
        guard let left = pronunciation(lhs), let right = pronunciation(rhs) else { return false }
        return left == right
    }
}
