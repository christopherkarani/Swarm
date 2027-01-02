import Foundation

/// What was said, as plain words: lower case, and numbers as digits. "Twenty-first at half past three p.m." becomes
/// `21st at half past 3 pm`. Speech recognition writes the same words in several ways.
enum Spoken {
    static func tokens(_ text: String) -> [String] {
        let text = text.lowercased().replacingOccurrences(of: "a.m", with: "am").replacingOccurrences(of: "p.m", with: "pm")
        let letters = Array(text)
        var raw: [String] = [], now = ""
        func close() {
            if !now.isEmpty { raw.append(now) }
            now = ""
        }
        for (index, letter) in letters.enumerated() {
            if letter.isLetter || letter.isNumber {
                // "3pm" is two words, and "5th" is one.
                if let last = now.last, last.isNumber, letter.isLetter, ["am", "pm"].contains(String(letters[index...].prefix { $0.isLetter })) { close() }
                now.append(letter)
            } else if letter == ":" || letter == ".", now.last?.isNumber == true, index + 1 < letters.count, letters[index + 1].isNumber {
                now.append(":")
            } else {
                close()
            }
        }
        close()
        return numbers(raw)
    }

    private static let small = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen",
                                "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    private static let smallth = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth", "eleventh", "twelfth",
                                  "thirteenth", "fourteenth", "fifteenth", "sixteenth", "seventeenth", "eighteenth", "nineteenth"]
    private static let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50]

    private static func numbers(_ words: [String]) -> [String] {
        var out: [String] = [], index = 0
        while index < words.count {
            let word = words[index], next = index + 1 < words.count ? words[index + 1] : ""
            index += 1
            if word == "o", next == "clock" {
                out.append("oclock")
                index += 1
            } else if let number = small.firstIndex(of: word) {
                out.append("\(number + 1)")
            } else if let number = smallth.firstIndex(of: word) {
                out.append(ordinal(number + 1))
            } else if let ten = tens[word] {
                if let one = small.prefix(9).firstIndex(of: next) { out.append("\(ten + one + 1)"); index += 1 }
                else if let one = smallth.prefix(9).firstIndex(of: next) { out.append(ordinal(ten + one + 1)); index += 1 }
                else { out.append("\(ten)") }
            } else if word == "twentieth" || word == "thirtieth" {
                out.append(ordinal(word == "twentieth" ? 20 : 30))
            } else {
                out.append(word)
            }
        }
        return out
    }

    private static func ordinal(_ number: Int) -> String {
        let end = (11 ... 13).contains(number) ? "th" : [1: "st", 2: "nd", 3: "rd"][number % 10] ?? "th"
        return "\(number)\(end)"
    }

    private static let fillers: Set<String> = ["a", "an", "the", "at", "on", "in", "by", "to", "of", "and", "or", "i", "we", "my", "our", "it", "is",
                                               "for", "with", "have", "need", "must", "should", "that", "this", "s", "me", "you", "your"]

    /// Without the words that are in every sentence.
    static func telling(_ tokens: [String]) -> [String] { tokens.filter { !fillers.contains($0) } }

    /// Whether these words were said, close to each other.
    static func occurs(_ text: String, in all: [String], share: Double) -> Bool {
        let own = tokens(text), telling = telling(own), wanted = Set(telling.isEmpty ? own : telling)
        guard !wanted.isEmpty else { return false }
        let need = Int((Double(wanted.count) * share).rounded(.up)), width = max(25, own.count * 2)
        var counts: [String: Int] = [:]
        for index in all.indices {
            if wanted.contains(all[index]) { counts[all[index], default: 0] += 1 }
            if index >= width, let count = counts[all[index - width]] { counts[all[index - width]] = count == 1 ? nil : count - 1 }
            if counts.count >= need { return true }
        }
        return false
    }
}
