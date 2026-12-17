import Foundation
import NaturalLanguage

struct LyricHighlightUnit: Equatable {
    let text: String
    let start: TimeInterval
    let end: TimeInterval
}

/// Preserve authored time ranges, merging Latin fragments into complete words.
/// Chinese characters remain separate; no letter-by-letter timing is invented.
enum LyricHighlightUnits {
    static func containsJapaneseKana(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3041...0x3096, 0x30A1...0x30FA, 0xFF66...0xFF9D: return true
            default: return false
            }
        }
    }

    static func make(for line: LyricLine, japanese: Bool = false, fallbackEnd: TimeInterval? = nil, estimate: Bool = false) -> [LyricHighlightUnit] {
        guard !line.syllables.isEmpty, line.syllables.map(\.text).joined() == line.text else {
            return estimate ? estimatedUnits(for: line, end: fallbackEnd, japanese: japanese || containsJapaneseKana(line.text)) : []
        }
        let splitJapanese = japanese || containsJapaneseKana(line.text)
        let timed = line.syllables.flatMap { syllable in
            let parts = splitJapanese ? untimedMotionUnits(syllable.text, japanese: true) : [syllable.text]
            let duration = syllable.endTime - syllable.startTime
            let step = duration.isFinite && duration > 0 && !parts.isEmpty ? duration / Double(parts.count) : 0
            return parts.enumerated().flatMap { index, part in
                let start = splitJapanese ? syllable.startTime + Double(index) * step : syllable.startTime
                let end = splitJapanese ? (step > 0 && index == parts.count - 1 ? syllable.endTime : start + step) : syllable.endTime
                return part.map { (character: $0, start: start, end: end) }
            }
        }
        var units = [LyricHighlightUnit]()
        let characters = timed.map(\.character)
        for range in unitRanges(characters, japanese: splitJapanese) {
            let group = timed[range]
            units.append(LyricHighlightUnit(text: String(characters[range]),
                start: group.map(\.start).min()!, end: group.map(\.end).max()!))
        }
        return units
    }

    // Distribute the available line time across words or characters.
    // Spaces and punctuation follow adjacent units without taking a time slot.
    private static func estimatedUnits(for line: LyricLine, end: TimeInterval?, japanese: Bool) -> [LyricHighlightUnit] {
        guard line.time.isFinite else { return [] }
        guard let end, end.isFinite, end > line.time else { return [] }
        let parts = japanese ? untimedMotionUnits(line.text, japanese: true) : estimatedTextUnits(line.text)
        let meaningful = parts.map { part in
            part.unicodeScalars.contains { CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0) }
        }
        let count = meaningful.filter { $0 }.count
        guard count > 0 else { return [] }
        let step = (end - line.time) / Double(count)
        var position = 0
        return parts.enumerated().map { index, text in
            if meaningful[index] {
                let start = line.time + Double(position) * step
                position += 1
                let finish = position == count ? end : line.time + Double(position) * step
                return LyricHighlightUnit(text: text, start: start, end: finish)
            }
            let time = line.time + Double(position) * step
            return LyricHighlightUnit(text: text, start: time, end: time)
        }
    }

    private static func estimatedTextUnits(_ text: String) -> [String] {
        // Languages such as Thai do not consistently separate words with spaces.
        let needsWordSegmentation = text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF: return true
            default: return false
            }
        }
        guard needsWordSegmentation else { return untimedMotionUnits(text) }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        var parts = [String]()
        var cursor = text.startIndex
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            if cursor < range.lowerBound { parts.append(contentsOf: text[cursor..<range.lowerBound].map(String.init)) }
            parts.append(String(text[range]))
            cursor = range.upperBound
            return true
        }
        if cursor < text.endIndex { parts.append(contentsOf: text[cursor...].map(String.init)) }
        return parts
    }

    // Split untimed lines for visual motion only; every unit keeps the same
    // line timestamp, so no artificial word-singing timings are introduced.
    static func untimedMotionUnits(_ text: String, japanese: Bool = false) -> [String] {
        let characters = Array(text)
        return unitRanges(characters, japanese: japanese || containsJapaneseKana(text))
            .map { String(characters[$0]) }
    }

    private static func unitRanges(_ characters: [Character], japanese: Bool) -> [Range<Int>] {
        var units = [Range<Int>]()
        var index = 0
        while index < characters.count {
            var end = index + 1
            if isWordCharacter(characters[index], japanese: japanese) {
                while end < characters.count {
                    let char = characters[end]
                    if isWordCharacter(char, japanese: japanese) { end += 1 }
                    else if ["'", "’", "-"].contains(String(char)), end + 1 < characters.count,
                            isWordCharacter(characters[end + 1], japanese: japanese) { end += 1 }
                    else { break }
                }
            }
            units.append(index..<end)
            index = end
        }
        return units
    }

    private static func isWordCharacter(_ character: Character, japanese: Bool) -> Bool {
        if japanese {
            if let ascii = character.asciiValue {
                return (65...90).contains(ascii) || (97...122).contains(ascii) || (48...57).contains(ascii)
            }
            return String(character).range(of: #"\A(?:\p{Latin}\p{M}*|\p{Nd})\z"#, options: .regularExpression) != nil
        }
        let isHan = character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF: return true
            default: return false
            }
        }
        return !isHan && character.unicodeScalars.contains {
            CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)
        }
    }
}
