import Foundation
import Swarm

@Generable public enum OrderKind: String {
    /// Goes `count` steps on, or back when it is negative. 0 reads the same step again.
    case walk
    /// Goes to step `count`. 0 is the last one.
    case goTo
    case pause
    case goOn
    case ingredients
    /// `count` is in seconds, or 0 if the person gave no time. `text` is its name.
    case timer
    /// `count` and `text` say which one. "all" is all of them.
    case cancelTimer
    case timeLeft
    case help
    /// Something polite that needs no answer.
    case nothing
    case question
}

/// One thing the person wants. Worked out by ordinary code, so that no model stands between them and "next".
@Generable public struct Order {
    public var kind: OrderKind
    public var count: Int
    public var text: String

    public init(_ kind: OrderKind, _ count: Int = 0, _ text: String = "") {
        self.kind = kind
        self.count = count
        self.text = text
    }
}

/// What was said, as orders. Messages that arrived together are on lines of their own.
public func ordersIn(_ text: String) -> [Order] {
    let lines = text.split(separator: "\n").map(String.init)
    let all = lines.flatMap { line -> [Order] in
        let words = Words.list(line)
        if words.isEmpty { return [] }
        return Commands.strict(words) ?? Commands.lenient(words) ?? [Order(.question, 0, line)]
    }
    return Commands.merged(all)
}

/// Commands in words that mean the same and that the voice never says itself. Nil if this isn't only commands.
public func plainCommand(_ text: String) -> String? {
    guard let orders = Commands.strict(Words.list(text)) else { return nil }
    let parts = orders.compactMap { order -> String? in
        switch order.kind {
        case .walk: order.count == 0 ? "repeat" : order.count > 0 ? (order.count == 1 ? "next" : "next \(order.count)") : (order.count == -1 ? "go back" : "go back \(-order.count) steps")
        case .goTo: order.count == 0 ? "go to the last step" : "go to step \(order.count)"
        case .pause: "pause"
        case .goOn: "continue"
        case .ingredients: "ingredients"
        case .timer: (order.count == 0 ? "set a timer" : "set a timer for \(order.count) seconds") + (order.text.isEmpty ? "" : " called \(order.text)")
        case .cancelTimer: order.text == "all" ? "cancel all timers" : "cancel the " + (order.count > 0 ? "\(order.count) second " : "") + (order.text.isEmpty ? "" : order.text + " ") + "timer"
        case .timeLeft: "how much time is left"
        case .help: "help"
        case .nothing, .question: nil
        }
    }
    return parts.isEmpty ? nil : parts.joined(separator: " and ")
}

/// Every plain command that is the person's also while the voice says the same words.
public let alwaysHeard: Set<String> = {
    var all: Set<String> = ["next", "go back", "repeat", "pause", "continue", "ingredients", "help", "set a timer", "cancel the timer", "cancel all timers", "how much time is left", "go to the last step"]
    for count in 2 ... 99 { all.formUnion(["next \(count)", "go back \(count) steps"]) }
    for step in 1 ... 99 { all.insert("go to step \(step)") }
    return all
}()

enum Commands {
    private static let phrases: [(words: [String], order: Order)] = {
        let all: [(Order, [String])] = [
            (Order(.walk, 1), ["next", "what's next", "whats next", "what is next", "what comes next", "what's the next", "what is the next", "go to the next", "read the next", "read me the next", "forward", "go forward", "skip", "skip this", "skip that", "skip it", "move on", "done", "i'm done", "i am done", "ready", "i'm ready", "i am ready", "next one"]),
            (Order(.walk, -1), ["back", "go back", "previous", "go to the previous", "the previous", "step back", "move back", "go backwards", "back up", "take me back"]),
            (Order(.walk, 0), ["repeat", "again", "say again", "say that again", "say it again", "one more time", "once more", "come again", "pardon", "what was that", "what did you say", "read that again", "read it again", "repeat that", "repeat it", "repeat this", "repeat the", "repeat the last", "repeat the current", "where am i", "where was i", "where were we", "which step", "what step am i on", "which step am i on", "what step is this", "current step", "this step again"]),
            (Order(.goOn), ["continue", "go on", "keep going", "resume", "carry on"]),
            (Order(.goTo, 1), ["start over", "start again", "begin again", "from the beginning", "from the start", "from the top", "start from the beginning", "go to the beginning", "go to the start", "go to the first step", "first step", "go back to the beginning", "go back to the start", "back to the beginning", "back to the start", "go back to the first step"]),
            (Order(.goTo, 0), ["go to the last step", "skip to the last step", "go to the end", "skip to the end"]),
            (Order(.pause), ["stop", "pause", "wait", "hold on", "hang on", "quiet", "be quiet", "silence", "hush", "shut up", "enough", "stop talking", "wait a moment", "wait a second", "wait a minute", "one moment", "just a moment", "just a second", "just a minute"]),
            (Order(.ingredients), ["ingredients", "what are the ingredients", "read the ingredients", "read me the ingredients", "list the ingredients", "tell me the ingredients", "what do i need", "what's in it", "what is in it"]),
            (Order(.help), ["help", "what can i say", "what can you do"]),
            (Order(.nothing), ["please", "okay", "ok", "and", "then", "now", "so", "hey", "um", "uh", "er", "alright", "all right", "right", "great", "good", "thanks", "thank you", "can you", "could you", "would you", "the", "yes", "yeah", "no", "just", "let's", "let us", "sorry", "well"]),
        ]
        return all.flatMap { order, texts in texts.map { ($0.split(separator: " ").map(String.init), order) } }.sorted { $0.0.count > $1.0.count }
    }()

    /// Nil unless every word belongs to a command.
    static func strict(_ words: [String]) -> [Order]? {
        guard !words.isEmpty else { return nil }
        if let order = whole(words) { return [order] }
        guard let found = read(words) else { return nil }
        let wanted = found.filter { $0.kind != .nothing }
        return wanted.isEmpty ? [Order(.nothing)] : merged(wanted)
    }

    /// A short sentence around one sure word, such as "uh next one mate".
    static func lenient(_ words: [String]) -> [Order]? {
        guard words.count <= 5, !words.contains(where: { ["don't", "not", "how", "much", "many", "timer", "to"].contains($0) }) else { return nil }
        let goesBack = zip(words, words.dropFirst()).contains { $0 == "go" && $1 == "back" }
        let found = [words.contains("next") ? 1 : nil, goesBack ? -1 : nil, words.contains("repeat") ? 0 : nil].compactMap { $0 }
        return found.count == 1 ? [Order(.walk, found[0])] : nil
    }

    /// Several steps in a row are one move, so that only the step where it ends is read.
    static func merged(_ orders: [Order]) -> [Order] {
        var all: [Order] = []
        for order in orders {
            if order.kind == .walk, let last = all.last, last.kind == .walk {
                all[all.count - 1].count += order.count
            } else if order.kind == .walk, let last = all.last, last.kind == .goTo, last.count > 0 {
                all[all.count - 1].count = max(1, last.count + order.count)
            } else if order.kind == .nothing, !all.isEmpty {
                continue
            } else { all.append(order) }
        }
        return all
    }

    /// What can only be understood as a whole.
    private static func whole(_ words: [String]) -> Order? {
        if let (seconds, end) = Words.duration(words, 0), end == words.count { return Order(.timer, seconds) }
        let asks = ["how", "what", "check", "what's"].contains(words[0])
        if asks, words.contains("left") || words.contains("remaining"), words.contains(where: { ["time", "long", "timer", "timers", "minutes"].contains($0) }),
           words.allSatisfy({ ["how", "what", "what's", "much", "many", "long", "time", "minutes", "is", "are", "there", "left", "remaining", "on", "the", "my", "timer", "timers", "do", "i", "we", "have"].contains($0) }) { return Order(.timeLeft) }
        if ["check the timer", "check my timer", "check the timers", "what about the timer"].contains(words.joined(separator: " ")) { return Order(.timeLeft) }
        return nil
    }

    private static func read(_ words: [String]) -> [Order]? {
        if words.isEmpty { return [] }
        if let (order, used) = walkTo(words) { return read(Array(words.dropFirst(used))).map { [order] + $0 } }
        // A timer's words end where the sentence does, or where another command begins.
        for end in 1 ... words.count where end == words.count || ["and", "then"].contains(words[end]) {
            if let order = timer(Array(words[..<end])), let rest = read(Array(words[end...])) { return [order] + rest }
        }
        for (phrase, order) in phrases where words.starts(with: phrase) {
            var order = order, used = phrase.count
            if order.kind == .walk, order.count != 0 {
                if let (number, end) = Words.number(words, used), number >= 1, number <= 99, number == number.rounded(), !Words.isUnit(words, end) {
                    order.count *= Int(number)
                    used = end
                }
                if used < words.count, ["step", "steps", "one", "ones"].contains(words[used]) { used += 1 }
                if used < words.count, words[used] == "twice" { order.count *= 2; used += 1 }
                if let (number, end) = Words.number(words, used), number >= 1, number <= 99, end < words.count, words[end] == "times" { order.count *= Int(number); used = end + 1 }
            } else if order.kind == .walk, used < words.count, words[used] == "step" { used += 1 }
            if let rest = read(Array(words.dropFirst(used))) { return [order] + rest }
        }
        return nil
    }

    /// "Go to step 3" and "step 3".
    private static func walkTo(_ words: [String]) -> (Order, Int)? {
        for start in [["go", "back", "to", "step"], ["go", "to", "step"], ["skip", "to", "step"], ["jump", "to", "step"], ["back", "to", "step"], ["read", "step"], ["repeat", "step"], ["step"]] where words.starts(with: start) {
            if let (number, end) = Words.number(words, start.count), number >= 1, number <= 99, number == number.rounded() { return (Order(.goTo, Int(number)), end) }
        }
        return nil
    }

    private static func timer(_ words: [String]) -> Order? {
        let words = Array(words.drop { ["please", "okay", "ok", "can", "could", "would", "you", "hey", "now"].contains($0) })
        guard let first = words.first else { return nil }
        // "Remind me in 10 minutes to stir."
        if words.count > 3, ["remind", "tell"].contains(first), words[1] == "me" {
            if words[2] == "in", let (seconds, end) = Words.duration(words, 3) {
                if end == words.count { return Order(.timer, seconds) }
                return words[end] == "to" && end + 1 < words.count ? Order(.timer, seconds, words[(end + 1)...].joined(separator: " ")) : nil
            }
            if words[2] == "to", let place = words.lastIndex(of: "in"), place > 3, let (seconds, end) = Words.duration(words, place + 1), end == words.count {
                return Order(.timer, seconds, words[3 ..< place].joined(separator: " "))
            }
            return nil
        }
        guard let place = words.firstIndex(where: { ["timer", "timers", "alarm"].contains($0) }) else { return nil }
        let small: Set = ["a", "an", "the", "my", "me", "another", "new", "for", "up", "please", "of", "on", "off", "one", "second"]
        let isCancel = ["cancel", "stop", "delete", "clear", "remove", "end", "turn"].contains(first) && (first != "turn" || words.contains("off"))
        let isSet = ["set", "start", "make", "put", "add", "create", "begin", "give", "timer", "a", "another", "new", "alarm"].contains(first) || Words.number(words, 0) != nil
        guard isCancel || isSet || place <= 2 && Words.duration(words, place + 1) != nil || place == 1 else { return nil }

        // What is left without the time and the words every timer has is its name.
        var seconds = 0, before: [String] = [], after: [String] = [], index = isCancel || ["set", "start", "make", "put", "add", "create", "begin", "give"].contains(first) ? 1 : 0
        while index < words.count {
            if index != place, seconds == 0, let (found, end) = Words.duration(words, index) {
                seconds = found
                index = end
                continue
            }
            if index < place { before.append(words[index]) } else if index > place { after.append(words[index]) }
            index += 1
        }
        before.removeAll(where: small.contains)
        if let last = after.last, last == "please" { after.removeLast() }
        // "for 10 minutes" leaves its "for".
        if after.first == "for", after.count == 1 || after[1] == "for" || ["called", "named"].contains(after[1]) { after.removeFirst() }
        if after == ["for"] { after = [] }
        if let start = after.first {
            guard ["for", "called", "named"].contains(start), after.count > 1 else { return nil }
            after = Array(after.dropFirst().drop { ["the", "my", "a"].contains($0) })
        }
        if after.last == "for" { after.removeLast() }
        let name = before + after
        let isName = name.count <= 4 && !name.contains { ["your", "is", "are", "over", "how", "what", "when", "much", "long", "until", "left", "i'll", "timer", "set", "minutes", "seconds", "hours"].contains($0) }
        guard isName else { return nil }
        if isCancel { return Order(.cancelTimer, seconds, words[place] == "timers" || name.contains("all") ? "all" : name.joined(separator: " ")) }
        guard words[place] != "timers", isSet || seconds > 0 else { return nil }
        // A name alone isn't enough to be sure.
        if seconds == 0, !isSet || first == "a" { return nil }
        return Order(.timer, seconds, name.joined(separator: " "))
    }
}

/// Words, numbers and times in what is said or written.
enum Words {
    static func list(_ text: String) -> [String] {
        var text = text.lowercased().replacingOccurrences(of: "’", with: "'")
        for (sign, plain) in [("½", "1/2"), ("¼", "1/4"), ("¾", "3/4"), ("⅓", "1/3"), ("⅔", "2/3")] { text = text.replacingOccurrences(of: sign, with: " \(plain) ") }
        for (pattern, with) in [(#"(?<=\d)\s*[-–—]\s*(?=\d)"#, " to "), (#"(?<=\d)(?=\p{L})"#, " "), (#"(?<=\d),(?=\d{3})"#, "")] { text = text.replacingOccurrences(of: pattern, with: with, options: .regularExpression) }
        let letters = Array(text)
        var words: [String] = [], word = ""
        for (index, letter) in letters.enumerated() {
            let isInside = index > 0 && index + 1 < letters.count
            let joins = isInside && (letter == "'" && letters[index - 1].isLetter || (letter == "." || letter == "/") && letters[index - 1].isNumber && letters[index + 1].isNumber)
            if letter.isLetter || letter.isNumber || joins { word.append(letter) } else if !word.isEmpty { words.append(word); word = "" }
        }
        return word.isEmpty ? words : words + [word]
    }

    private static let small = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen"]
    private static let tens = ["twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90]

    private static func digits(_ word: String) -> Double? {
        let parts = word.split(separator: "/")
        if parts.count == 2, let top = Double(parts[0]), let bottom = Double(parts[1]), bottom > 0 { return top / bottom }
        return word.first?.isNumber == true ? Double(word) : nil
    }

    /// The number that begins at this word, and where it ends.
    static func number(_ words: [String], _ start: Int) -> (Double, Int)? {
        guard start < words.count else { return nil }
        if let whole = digits(words[start]) {
            if start + 1 < words.count, words[start + 1].contains("/"), !words[start].contains("/"), let part = digits(words[start + 1]) { return (whole + part, start + 2) }
            return (whole, start + 1)
        }
        if let whole = tens[words[start]] {
            if start + 1 < words.count, let one = small.firstIndex(of: words[start + 1]), (1 ... 9).contains(one) { return (Double(whole + one), start + 2) }
            return (Double(whole), start + 1)
        }
        return small.firstIndex(of: words[start]).map { (Double($0), start + 1) }
    }

    private static func unit(_ words: [String], _ place: Int) -> Int? {
        guard place < words.count else { return nil }
        return switch words[place] {
        case "hour", "hours", "hr", "hrs", "h": 3600
        case "minute", "minutes", "min", "mins": 60
        case "second", "seconds", "sec", "secs": 1
        default: nil
        }
    }

    static func isUnit(_ words: [String], _ place: Int) -> Bool { unit(words, place) != nil }

    /// The time that begins at this word, in seconds, and where it ends. Of "10 to 12 minutes" it is the shorter one.
    static func duration(_ words: [String], _ start: Int) -> (Int, Int)? {
        var total = 0.0, place = start, last = Int.max
        while let (amount, size, end) = part(words, total > 0 && place < words.count && words[place] == "and" ? place + 1 : place), size < last {
            total += amount * Double(size)
            last = size
            place = end
        }
        return total >= 1 && total <= 86400 ? (Int(total.rounded()), place) : nil
    }

    private static func part(_ words: [String], _ start: Int) -> (Double, Int, Int)? {
        func has(_ text: String, at place: Int) -> Int? {
            let list = text.split(separator: " ").map(String.init)
            return words.dropFirst(place).starts(with: list) ? place + list.count : nil
        }
        for (text, amount) in [("half an", 0.5), ("half a", 0.5), ("half", 0.5), ("a quarter of an", 0.25), ("quarter of an", 0.25), ("three quarters of an", 0.75), ("a couple of", 2), ("a couple", 2), ("an", 1), ("a", 1)] {
            guard let end = has(text, at: start), let size = unit(words, end) else { continue }
            return withRest(amount, size, end + 1)
        }
        guard let (amount, first) = number(words, start) else { return nil }
        var place = first
        if let end = has("and a half", at: place), let size = unit(words, end) { return (amount + 0.5, size, end + 1) }
        if place < words.count, ["to", "or"].contains(words[place]), let (_, end) = number(words, place + 1), unit(words, end) != nil { place = end }
        guard let size = unit(words, place) else { return nil }
        return withRest(amount, size, place + 1)

        // "An hour and a half."
        func withRest(_ amount: Double, _ size: Int, _ place: Int) -> (Double, Int, Int) {
            if let end = has("and a half", at: place), unit(words, end) == nil { return (amount + 0.5, size, end) }
            if let end = has("and a quarter", at: place), unit(words, end) == nil { return (amount + 0.25, size, end) }
            return (amount, size, place)
        }
    }

    /// Every time a text mentions, in seconds.
    static func durations(_ text: String) -> [Int] {
        let words = list(text)
        var found: [Int] = [], place = 0
        while place < words.count {
            if let (seconds, end) = duration(words, place) { found.append(seconds); place = end } else { place += 1 }
        }
        return found
    }
}

/// A time as it is spoken, such as "1 hour and 5 minutes".
public func spokenTime(_ seconds: Int) -> String {
    let parts = [(seconds / 3600, "hour"), (seconds / 60 % 60, "minute"), (seconds % 60, "second")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)\($0.0 == 1 ? "" : "s")" }
    return parts.isEmpty ? "0 seconds" : parts.joined(separator: " and ")
}
