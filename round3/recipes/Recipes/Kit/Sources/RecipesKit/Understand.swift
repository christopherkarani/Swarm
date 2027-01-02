import Foundation
import Swarm

@Generable public enum WishKind: String {
    case next, back, `repeat`, step, start, greet, ingredients, quiet, setTimer, readTimers, cancelTimer, question
}

/// What the person wants. Worked out by ordinary code, so that the same word does the same thing every time.
@Generable public struct Wish {
    public var kind: WishKind
    /// Steps to go, the number of a step, or the seconds of a timer. 0 when a timer came without a time.
    public var number: Int
    /// What a timer is for.
    public var label: String?
}

/// What `Headset.press` is given to hear where the person was.
public let greeting = "Let's cook"

/// Reads what was said. Only when the whole of it is a command does it count as one. Everything else is a question.
public func understand(_ said: String) -> Wish {
    let all = words(said)
    // The app says this when cooking begins.
    if said == greeting { return Wish(kind: .greet, number: 0, label: nil) }
    if let timer = timerWish(all) { return timer }
    // "Okay, next step please."
    let fillers: Set<String> = ["ok", "okay", "please", "now", "um", "uh", "so", "and", "hey", "then", "alright", "the", "a", "just", "well"]
    var plain = all.filter { !fillers.contains($0) }
    for polite in [["can", "you"], ["could", "you"], ["would", "you"], ["let's"], ["let", "us"], ["i", "want", "to"]] where plain.starts(with: polite) {
        plain.removeFirst(polite.count)
    }
    if plain.isEmpty { return Wish(kind: .quiet, number: 0, label: nil) }

    // "Next, next" is two steps.
    for times in 1 ... 5 where plain.count % times == 0 {
        let size = plain.count / times, phrase = Array(plain.prefix(size))
        guard (0 ..< times).allSatisfy({ Array(plain[$0 * size ..< ($0 + 1) * size]) == phrase }) else { continue }
        if let kind = phrases[phrase.joined(separator: " ")] { return Wish(kind: kind, number: times, label: nil) }
    }
    // "Go to step 3", "go back two steps".
    var rest = plain
    for opening in [["go", "to"], ["jump", "to"], ["skip", "to"], ["go"]] where rest.starts(with: opening) { rest.removeFirst(opening.count); break }
    if rest.count == 2, rest[0] == "step" || rest[0] == "number", let number = wholeNumber(rest[1]) { return Wish(kind: .step, number: number, label: nil) }
    if rest.count == 2 || rest.count == 3 && rest[2].hasPrefix("step"), rest[0] == "back" || rest[0] == "forward", let number = wholeNumber(rest[1]) {
        return Wish(kind: rest[0] == "back" ? .back : .next, number: number, label: nil)
    }
    return Wish(kind: .question, number: 0, label: nil)
}

private let phrases: [String: WishKind] = {
    let all: [WishKind: [String]] = [
        .next: ["next", "next step", "next one", "go next", "go to next step", "go to next", "go on", "continue", "carry on", "move on", "keep going", "go forward", "forward",
                "skip", "what's next", "what is next", "what's next step", "what is next step", "what do i do next", "done", "i'm done", "i am done", "ready", "i'm ready", "i am ready",
                "read next step", "read next one", "give me next step", "tell me next step"],
        .back: ["back", "go back", "previous", "previous step", "previous one", "go to previous step", "step back", "go back step", "go back one", "go back one step", "one back",
                "one step back", "back up", "go to previous", "read previous step"],
        .repeat: ["repeat", "again", "repeat that", "repeat it", "repeat this", "repeat step", "repeat this step", "repeat that step", "say that again", "say it again", "say again", "one more time",
                  "once more", "what was that", "what", "pardon", "come again", "read it again", "read that again", "read again", "where am i", "where was i", "where are we", "where were we",
                  "what step am i on", "which step am i on", "current step", "repeat that again", "repeat again"],
        .start: ["start over", "start again", "begin again", "from beginning", "start from beginning", "go to beginning", "go back to beginning", "first step", "go to first step", "go back to start", "from start", "start"],
        .ingredients: ["ingredients", "what do i need", "read ingredients", "read me ingredients", "tell me ingredients", "list ingredients", "what are ingredients", "what ingredients do i need", "repeat ingredients"],
        .quiet: ["stop", "pause", "wait", "quiet", "be quiet", "hold on", "stop talking", "silence", "shush", "shut up", "one moment", "yes", "no", "yeah", "thanks", "thank you", "great", "got it", "cool"],
    ]
    return Dictionary(uniqueKeysWithValues: all.flatMap { kind, texts in texts.map { ($0, kind) } })
}()

// MARK: Timers

private func timerWish(_ all: [String]) -> Wish? {
    var plain = all
    while let first = plain.first, ["ok", "okay", "please", "now", "um", "uh", "so", "and", "hey", "then", "can", "could", "would", "will", "you", "alright"].contains(first) { plain.removeFirst() }
    guard let first = plain.first else { return nil }
    let text = plain.joined(separator: " ")
    let waits = ["how much time is left", "how much time left", "how long is left", "how long left", "how much longer", "how much time do i have left", "time left"]
    if waits.contains(text) { return Wish(kind: .readTimers, number: 0, label: nil) }

    let hasTimer = plain.contains { ["timer", "timers", "alarm", "alarms"].contains($0) }
    if first == "remind", let seconds = seconds(in: plain) { return Wish(kind: .setTimer, number: seconds, label: nil) }
    guard hasTimer else { return nil }
    if ["cancel", "stop", "delete", "remove", "clear", "end", "turn"].contains(first) { return Wish(kind: .cancelTimer, number: seconds(in: plain) ?? 0, label: plain.contains("all") || plain.contains("timers") ? "all" : label(in: plain)) }
    if ["how", "what", "what's", "check", "is", "are", "which"].contains(first) { return Wish(kind: .readTimers, number: 0, label: nil) }
    // "7 minute timer" and "timer for 7 minutes", but not "Timer set for 7 minutes" or "6 minutes left on the 7 minute timer".
    let second = plain.dropFirst().first ?? ""
    let isShort = ["timer", "alarm"].contains(plain.last) && plain.count < 8 && !plain.contains("left") && !plain.contains("on")
    if ["set", "start", "put", "make", "add", "create", "give", "begin"].contains(first) || first == "timer" && ["for", "of"].contains(second) || first == "i" && ["need", "want"].contains(second)
        || (["another", "new", "a", "an"].contains(first) || number(first) != nil) && (isShort || second == "timer") {
        return Wish(kind: .setTimer, number: seconds(in: plain) ?? 0, label: label(in: plain))
    }
    return nil
}

/// What is left of "set a pasta timer for 7 minutes": "pasta".
private func label(in words: [String]) -> String? {
    let others: Set<String> = ["set", "start", "put", "make", "add", "create", "give", "begin", "cancel", "stop", "delete", "remove", "clear", "end", "turn", "off", "on", "timer", "timers", "alarm",
                               "alarms", "for", "the", "a", "an", "my", "me", "please", "called", "named", "of", "and", "to", "or", "in", "with", "another", "new", "now", "i", "need", "want", "it",
                               "that", "this", "all", "up", "at", "from", "thanks", "okay", "ok"]
    let left = words.filter { !others.contains($0) && unit($0) == nil && number($0) == nil && !["half", "quarter", "quarters", "hundred"].contains($0) }
    return left.isEmpty ? nil : left.joined(separator: " ")
}

private func unit(_ word: String) -> Double? {
    switch word {
    case "second", "seconds", "sec", "secs": 1
    case "minute", "minutes", "min", "mins": 60
    case "hour", "hours", "hr", "hrs": 3600
    default: nil
    }
}

private let small = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
private let tens = ["twenty": 20.0, "thirty": 30, "forty": 40, "fourty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90]

private func number(_ word: String) -> Double? {
    if let index = small.firstIndex(of: word) { return Double(index) }
    if let ten = tens[word] { return ten }
    let parts = word.split(separator: "/")
    if parts.count == 2, let top = Double(parts[0]), let bottom = Double(parts[1]), bottom > 0 { return top / bottom }
    guard word.first?.isNumber == true else { return nil }
    return Double(word)
}

private func wholeNumber(_ word: String) -> Int? { number(word).flatMap { $0 == $0.rounded() && $0 < 1000 ? Int($0) : nil } }

/// "An hour and a half" is 5400. Nil when no time is named, or when it isn't clear, as in "7 to 10 minutes".
func seconds(in words: [String]) -> Int? {
    var total = 0.0, open: Double?, last: Double?, before = ""
    for (index, word) in words.enumerated() {
        let after = index + 1 < words.count ? words[index + 1] : ""
        defer { if word != "and" { before = word } }
        if let size = unit(word) {
            guard let count = open else { return nil }
            total += count * size
            open = nil
            last = size
        } else if word == "a" || word == "an" {
            if open == nil, unit(after) != nil || after == "hundred" { open = 1 }
        } else if word == "half" {
            if let count = open { open = count + 0.5 } else if let last, unit(after) == nil, after != "a", after != "an" { total += last / 2 } else { open = 0.5 }
        } else if word == "quarter" || word == "quarters" {
            if before == "three" || before == "3", open == 3 { open = 0.75 } else if let count = open { open = count + 0.25 } else if let last, unit(after) == nil, after != "of" { total += last / 4 } else { open = 0.25 }
        } else if word == "hundred" {
            open = (open ?? 1) * 100
        } else if let value = number(word) {
            guard let count = open else { open = value; continue }
            // "Twenty five", "a hundred and twenty", "1 1/2". Two other numbers in a row aren't one time.
            guard tens[before] != nil && value < 10 && value >= 1 || before == "hundred" && value < 100 || word.contains("/") && value < 1 else { return nil }
            open = count + value
        } else if open != nil, ["to", "or", "till", "until"].contains(word) { return nil }
    }
    if let count = open {
        // "1 hour 20".
        guard last == 3600, count < 60 else { return nil }
        total += count * 60
    }
    let whole = Int(total.rounded())
    return (1 ... 86400).contains(whole) ? whole : nil
}

func words(_ text: String) -> [String] {
    var text = text.lowercased().replacingOccurrences(of: "’", with: "'")
    for (sign, plain) in ["½": " 1/2", "¼": " 1/4", "¾": " 3/4", "-": " ", "–": " ", ",": " ", "\n": " "] { text = text.replacingOccurrences(of: sign, with: plain) }
    return text.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }
}

/// "7 minutes", "1 hour and 30 minutes".
public func spoken(seconds: Int) -> String {
    let parts = [(seconds / 3600, "hour"), (seconds % 3600 / 60, "minute"), (seconds % 60, "second")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
    return parts.isEmpty ? "0 seconds" : parts.joined(separator: " and ")
}
