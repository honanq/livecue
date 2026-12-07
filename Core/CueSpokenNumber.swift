import Foundation

/// Canonical unsigned integers only (0...9999); no dates, decimals, digit strings, or 万/亿 guesses.
/// Used as atomic alignment edges, never to replace source characters or UI offsets.
enum CueSpokenNumber {
    struct Run {
        var start: Int
        var value: Int
    }

    static func runs(_ text: [Character]) -> [Int: Run] {
        let digits = Array("零一二三四五六七八九")
        let chinese = Set("零一二三四五六七八九十百千")
        let arabic = Set("0123456789")
        var result: [Int: Run] = [:]
        var index = 0
        while index < text.count {
            let start = index
            let isArabic = arabic.contains(text[index])
            guard isArabic || chinese.contains(text[index]) else { index += 1; continue }
            let allowed = isArabic ? arabic : chinese
            while index < text.count, allowed.contains(text[index]) { index += 1 }
            let literal = String(text[start..<index])
            if isArabic {
                if literal.count <= 4, let value = Int(literal), String(value) == literal {
                    result[index] = Run(start: start, value: value)
                }
            } else {
                var total = 0
                var digit = 0
                for character in text[start..<index] {
                    if let value = digits.firstIndex(of: character) { digit = value }
                    else {
                        let unit = character == "十" ? 10 : (character == "百" ? 100 : 1000)
                        total += max(1, digit) * unit
                        digit = 0
                    }
                }
                total += digit
                if total <= 9999, spelling(total) == literal {
                    result[index] = Run(start: start, value: total)
                }
            }
        }
        return result
    }

    private static func spelling(_ value: Int) -> String {
        let digits = Array("零一二三四五六七八九")
        if value == 0 { return "零" }
        var result = ""
        var remainder = value
        var zero = false
        for (unit, suffix) in [(1000, "千"), (100, "百"), (10, "十"), (1, "")] {
            let digit = remainder / unit
            remainder %= unit
            if digit > 0 {
                if zero { result.append("零") }
                if !(unit == 10 && digit == 1 && result.isEmpty) { result.append(digits[digit]) }
                result += suffix
                zero = false
            } else if !result.isEmpty && remainder > 0 { zero = true }
        }
        return result
    }
}
