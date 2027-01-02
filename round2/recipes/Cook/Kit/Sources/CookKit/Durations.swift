import Foundation

/// A length of time that was said or written, such as "8 to 10 minutes".
struct Duration: Equatable {
    /// The shorter end, if it was a range.
    var seconds: Int
    /// Which words it was made of.
    var words: Range<Int>
}

/// Lowercase words without signs. Numbers keep their point and their fraction, and a comma is a word of its own.
func words(_ text: String) -> [String] {
    var text = text.lowercased().replacingOccurrences(of: "’", with: "'")
    for (sign, plain) in ["½": " 1/2", "¼": " 1/4", "¾": " 3/4", "⅓": " 1/3", "⅔": " 2/3", "–": " to ", "—": " , ", ",": " , ", ";": " , "] {
        text = text.replacingOccurrences(of: sign, with: plain)
    }
    // "8-10" is a range, and "ten-minute" two words.
    text = text.replacingOccurrences(of: #"(\d)\s*-\s*(\d)"#, with: "$1 to $2", options: .regularExpression)
    // "10min" is two words too.
    text = text.replacingOccurrences(of: #"(\d)([a-z])"#, with: "$1 $2", options: .regularExpression)
    return text.split { !$0.isLetter && !$0.isNumber && !"'./,".contains($0) }
        .map { $0 == "," ? "," : $0.trimmingCharacters(in: CharacterSet(charactersIn: "./'")) }.filter { !$0.isEmpty }
}

private let small: [String: Double] = {
    let names = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen",
                 "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    return Dictionary(uniqueKeysWithValues: names.enumerated().map { ($0.element, Double($0.offset)) })
}()
private let tens: [String: Double] = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90]
private let units: [String: Double] = [
    "h": 3600, "hr": 3600, "hrs": 3600, "hour": 3600, "hours": 3600, "min": 60, "mins": 60, "minute": 60, "minutes": 60,
    "s": 1, "sec": 1, "secs": 1, "second": 1, "seconds": 1,
]

/// The number that begins at this word, and the word after it.
func number(_ words: [String], at start: Int) -> (value: Double, end: Int)? {
    guard words.indices.contains(start) else { return nil }
    func fraction(_ index: Int) -> Double? {
        guard words.indices.contains(index) else { return nil }
        let parts = words[index].split(separator: "/").compactMap { Double($0) }
        return words[index].contains("/") && parts.count == 2 && parts[1] != 0 ? parts[0] / parts[1] : nil
    }
    let word = words[start]
    if let value = fraction(start) { return (value, start + 1) }
    if let value = tens[word] {
        if words.indices.contains(start + 1), let one = small[words[start + 1]], (1 ... 9).contains(one) { return (value + one, start + 2) }
        return (value, start + 1)
    }
    guard let value = small[word] ?? (word.first?.isNumber == true ? Double(word) : nil), value < 100_000 else { return nil }
    if let more = fraction(start + 1) { return (value + more, start + 2) }
    if words.count > start + 3, words[start + 1 ... start + 3].elementsEqual(["and", "a", "half"]) { return (value + 0.5, start + 4) }
    return (value, start + 1)
}

/// Every length of time in a text, in order.
func durations(_ text: [String]) -> [Duration] {
    func one(_ start: Int) -> (seconds: Double, unit: Double, end: Int)? {
        var index = start, value: Double
        func skip(_ words: String...) { while text.indices.contains(index), words.contains(text[index]) { index += 1 } }
        if let found = number(text, at: index) {
            (value, index) = found
            if text.indices.contains(index), ["quarters", "quarter"].contains(text[index]) { value /= 4; index += 1; skip("of", "an") }
        } else if ["a", "an", "another"].contains(text[index]) {
            value = 1
            index += 1
            skip("couple", "few") // Too vague to count: no unit follows, or it isn't 1.
            if index > start + 1 { return nil }
            if text.indices.contains(index), text[index] == "half" { value = 0.5; index += 1 }
            if text.indices.contains(index), text[index] == "quarter" { value = 0.25; index += 1; skip("of", "an") }
        } else if text[index] == "half" { value = 0.5; index += 1; skip("a", "an")
        } else if text[index] == "quarter" { value = 0.25; index += 1; skip("of", "an")
        } else { return nil }
        if text.indices.contains(index), ["to", "or"].contains(text[index]), let more = number(text, at: index + 1) { index = more.end }
        skip("more")
        guard text.indices.contains(index), let unit = units[text[index]] else { return nil }
        // "A second egg" is no time.
        if text[start] == "a", text[index] == "second", text.indices.contains(index + 1), text[index + 1] != "," { return nil }
        index += 1
        if text.count >= index + 3, text[index ..< index + 3].elementsEqual(["and", "a", "half"]) { value += 0.5; index += 3 }
        return (value * unit, unit, index)
    }
    var found: [Duration] = [], index = 0
    while index < text.count {
        guard var (seconds, unit, end) = one(index) else { index += 1; continue }
        // "1 hour 20 minutes" is one length.
        while true {
            let next = end < text.count && text[end] == "and" ? end + 1 : end
            guard next < text.count, let more = one(next), more.unit < unit else { break }
            (seconds, unit, end) = (seconds + more.seconds, more.unit, more.end)
        }
        if seconds >= 1, seconds <= 48 * 3600 { found.append(Duration(seconds: Int(seconds.rounded()), words: index ..< end)) }
        index = end
    }
    return found
}

/// "1 hour and 20 minutes".
func spoken(seconds: Int) -> String {
    let parts = [(seconds / 3600, "hour"), (seconds / 60 % 60, "minute"), (seconds % 60, "second")].filter { $0.0 > 0 }
        .map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
    return parts.isEmpty ? "0 seconds" : listed(parts, "and")
}

func listed(_ things: [String], _ word: String) -> String {
    things.count < 2 ? things.first ?? "" : things.dropLast().joined(separator: ", ") + " \(word) " + things.last!
}
