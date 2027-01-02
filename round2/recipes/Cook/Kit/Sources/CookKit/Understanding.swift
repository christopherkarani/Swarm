import Foundation
import Swarm

// What was said, in plain code: it takes no time, works without a model, and gives the same answer each time.

private let fillers: Set<String> = ["please", "ok", "okay", "hey", "um", "uh", "er", "and", "now", "so", "alright", "right", "then", "just", "well", "oh", ","]
private let phrases: [(WishKind, [String])] = [
    (.next, ["next", "next step", "next one", "the next step", "the next one", "go on", "continue", "carry on", "move on", "go ahead", "keep going", "forward", "go forward",
             "skip", "skip it", "skip this", "skip this step", "done", "i'm done", "that's done", "it's done", "finished", "i'm finished", "ready", "i'm ready",
             "what's next", "what is next", "what now", "what's the next step", "what is the next step", "what do i do next", "go to the next step", "read the next step",
             "next step please", "start", "begin", "let's start", "let's begin", "let's go", "start cooking"]),
    (.back, ["back", "go back", "previous", "previous step", "the previous step", "go to the previous step", "one back", "go one back", "step back", "go back one", "go back one step",
             "go back a step", "one step back", "back up", "the step before", "what was the step before"]),
    (.again, ["repeat", "repeat that", "repeat it", "repeat this step", "repeat the step", "again", "say that again", "say it again", "say again", "read that again", "read it again",
              "what", "what was that", "pardon", "sorry", "come again", "once more", "one more time", "where am i", "where was i", "where were we", "where are we",
              "what step am i on", "which step am i on", "what step is this", "what's this step", "what's the step", "current step", "this step", "read this step", "read the step",
              "what do i do", "what should i do", "i didn't hear that", "i didn't catch that"]),
    (.startOver, ["start over", "start again", "restart", "begin again", "from the beginning", "from the start", "from the top", "start from the beginning", "start from the top",
                  "go back to the beginning", "go back to the start", "go to the beginning"]),
    (.ingredients, ["ingredients", "the ingredients", "what are the ingredients", "read the ingredients", "read me the ingredients", "list the ingredients", "what do i need", "what do we need",
                    "what goes in", "what goes in it", "what's in it", "what are all the ingredients"]),
    (.recipes, ["recipes", "my recipes", "what recipes do i have", "which recipes do i have", "what recipes are there", "list my recipes", "list the recipes", "read my recipes",
                "what can i cook", "what can i make", "what can we cook", "what can we make", "what do you have"]),
    (.quiet, ["stop", "stop it", "stop talking", "wait", "wait a second", "wait a minute", "wait a moment", "just a second", "one moment", "one second", "hold on", "hang on", "quiet", "be quiet", "hush",
              "shut up", "enough", "that's enough", "pause", "thanks", "thank you", "never mind", "nevermind", "cancel", "no", "no thanks", "got it", "good", "great", "perfect", "yes", "yeah", "yep", "sure", "i heard you"]),
    (.help, ["help", "help me", "what can i say", "what can you do", "how does this work"]),
]
private let plain = Dictionary(phrases.flatMap { kind, all in all.map { ($0, kind) } }) { first, _ in first }

/// Words without fillers at either end.
private func core(_ all: [String]) -> [String] {
    Array(all.drop { fillers.contains($0) }.reversed().drop { fillers.contains($0) }.reversed())
}

/// What this whole sentence means, if it is one of the fixed ones. It doesn't depend on the recipe.
func command(_ text: String) -> WishKind? {
    let all = words(text)
    if let kind = plain[all.joined(separator: " ")] { return kind }
    if [["and", "then"], ["now", "what"], ["and", "now"]].contains(all) { return .next }
    let rest = core(all)
    return rest.isEmpty ? (all.isEmpty ? nil : .quiet) : plain[rest.joined(separator: " ")]
}

/// What the person wants, or nil if it takes a model to tell.
func understand(_ text: String, _ kitchen: Kitchen) -> Wish? {
    // Two things said in a row arrive as two lines. The place already moved for the first only if it was done, so the last one counts.
    let text = text.split(separator: "\n").last.map(String.init) ?? text
    let all = core(words(text)), set = Set(all)
    // At the start it asks "Shall we begin?".
    if kitchen.open != nil, kitchen.step == 0, ["yes", "yeah", "yep", "sure", "yes please", "ok", "okay"].contains(words(text).joined(separator: " ")) { return Wish(kind: .next) }
    if let kind = command(text) { return Wish(kind: kind) }
    if !set.isDisjoint(with: ["don't", "not", "never", "didn't"]) { return nil }
    return both(all, kitchen) ?? timer(all, kitchen) ?? step(all, kitchen) ?? recipe(all, kitchen) ?? question(all, kitchen)
}

/// "Set a timer for ten minutes and go on", in either order.
private func both(_ all: [String], _ kitchen: Kitchen) -> Wish? {
    for index in all.indices where ["and", "then"].contains(all[index]) {
        let first = Array(all[..<index]), second = Array(all[(index + 1)...])
        for (timing, moving) in [(first, second), (second, first)] {
            guard let move = command(moving.joined(separator: " ")), [.next, .back, .again].contains(move), var wish = timer(timing, kitchen), wish.kind == .startTimer else { continue }
            // "Go on and start the timer" means the timer of the next step, so that one is for the model or to be said in two sentences.
            guard wish.seconds != nil || timing == first else { continue }
            wish.thenMove = move
            return wish
        }
    }
    return nil
}

// MARK: Timers

private let timerWords: Set<String> = ["timer", "timers", "alarm", "countdown"]
private let notLabels: Set<String> = [
    "set", "start", "a", "an", "the", "timer", "timers", "alarm", "countdown", "for", "of", "to", "me", "in", "remind", "please", "can", "could", "you", "put", "on", "my", "new", "another",
    "called", "named", "with", "and", "make", "i", "need", "want", "give", "let", "know", "begin", "run", "another", "when", "after", "that", "this", "it", ",", "stop", "cancel", "turn", "off", "delete",
    "end", "clear", "how", "long", "much", "time", "is", "left", "remaining", "what's", "what", "on", "more", "still", "until", "does", "have", "has", "time's", "check", "go", "minutes", "at",
]

/// What a timer is for, from the words around the length.
func label(_ all: [String], without duration: Range<Int>?) -> String? {
    var parts = [all[...]]
    if let duration { parts = [all[..<duration.lowerBound], all[duration.upperBound...]] }
    let names = parts.map { part -> [String] in
        // "remind me in 10 minutes to check the oven" keeps its verb.
        if let verb = part.firstIndex(of: "to"), part.startIndex == verb { return Array(part.dropFirst()) }
        return Array(part.drop { notLabels.contains($0) }.reversed().drop { notLabels.contains($0) }.reversed())
    }
    return names.filter { !$0.isEmpty }.max { $0.count < $1.count }.map { $0.prefix(6).filter { $0 != "," }.joined(separator: " ") }
}

private func timer(_ all: [String], _ kitchen: Kitchen) -> Wish? {
    let set = Set(all), mentions = !set.isDisjoint(with: timerWords), times = durations(all)
    func timeLeft() -> Wish { Wish(kind: .timeLeft, label: label(all, without: nil)) }
    if mentions, !set.isDisjoint(with: ["stop", "cancel", "delete", "clear", "end", "off", "kill", "remove"]) { return Wish(kind: .stopTimer, label: label(all, without: nil)) }
    if let time = times.first {
        let isBare = time.words == all.indices || time.words.upperBound == all.count && time.words.lowerBound == 1 && ["for", "in"].contains(all[0])
            || time.words.lowerBound == 0 && all[time.words.upperBound] == "for"
        let isWish = mentions || set.contains("remind") || all.first.map { ["set", "start"].contains($0) } == true
        // "How long is left of the 10 minutes" and "add 5 minutes" are something else.
        if isBare || isWish && set.isDisjoint(with: ["how", "left", "add", "extend", "longer", "what"]) {
            return times.count == 1 ? Wish(kind: .startTimer, seconds: time.seconds, label: label(all, without: time.words)) : nil
        }
        return nil
    }
    let asksTime = set.contains("left") || set.contains("remaining") || set.contains("longer") || all.suffix(2) == ["to", "go"]
    if set.isDisjoint(with: ["step", "steps"]), asksTime, set.contains("how") || set.contains("time") { return timeLeft() }
    guard mentions else { return nil }
    if !set.isDisjoint(with: ["set", "start", "begin", "put", "make", "need", "run"]) { return Wish(kind: .startTimer, label: label(all, without: nil)) }
    return !set.isDisjoint(with: ["how", "check", "what", "what's"]) || set.isSubset(of: timerWords.union(["the", "my"])) ? timeLeft() : nil
}

// MARK: Steps and recipes

private let ordinals = ["first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth"]

private func step(_ all: [String], _ kitchen: Kitchen) -> Wish? {
    guard all.contains("step"), let recipe = kitchen.open else { return nil }
    let around: Set = ["go", "to", "back", "read", "me", "what", "what's", "is", "the", "jump", "skip", "take", "show", "tell", "step", "number", "repeat", "again", "move", "continue", "from", "at", "with", "start", "we", "were", "i", "was", "on", "i'm"]
    let rest = all.filter { !around.contains($0) }
    if ["final"] == rest { return Wish(kind: .goTo, step: recipe.steps.count) }
    if rest.count == 1, let place = ordinals.firstIndex(of: rest[0]) { return Wish(kind: .goTo, step: place + 1) }
    guard let found = number(rest, at: 0), found.end == rest.count, found.value == found.value.rounded() else { return nil }
    return Wish(kind: .goTo, step: Int(found.value))
}

/// So that "eggs" finds "egg", and "tomatoes" "tomato".
func stem(_ word: String) -> String {
    if word.count > 4, word.hasSuffix("oes") { return String(word.dropLast(2)) }
    if word.count > 4, word.hasSuffix("ies") { return word.dropLast(3) + "y" }
    return word.count > 3 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word
}

private let small: Set<String> = ["a", "an", "the", "my", "some", "of", "with", "and", "for", "recipe", "me", "to", "us", ",", "please"]

private func recipe(_ all: [String], _ kitchen: Kitchen) -> Wish? {
    let verbs: Set = ["make", "cook", "bake", "open", "start", "prepare", "do", "switch", "let's", "i", "want", "we", "i'd", "like", "try", "can", "read", "go", "back", "continue", "begin"]
    let isWish = !Set(all).isDisjoint(with: ["make", "cook", "bake", "open", "start", "prepare", "do", "switch", "let's", "try", "read", "back", "continue", "begin"]) && !Set(all).contains("how")
    let wanted = Set(all.filter { !small.contains($0) && !verbs.contains($0) }.map(stem))
    guard !wanted.isEmpty else { return nil }
    let fitting = kitchen.recipes.filter { wanted.isSubset(of: Set(words($0.title).map(stem))) }
    guard !fitting.isEmpty else { return nil }
    if let same = fitting.first(where: { Set(words($0.title).filter { !small.contains($0) }.map(stem)) == wanted }) { return Wish(kind: .open, recipes: [same.id]) }
    // Without a verb, "butter" is more likely about the recipe than the name of another one.
    return isWish || kitchen.open == nil ? Wish(kind: .open, recipes: fitting.map(\.id)) : nil
}

// MARK: Questions

private let aroundThings: Set<String> = small.union([
    "how", "much", "many", "do", "does", "i", "we", "you", "need", "needs", "is", "are", "was", "were", "it", "in", "into", "there", "add", "use", "put", "have", "should", "go", "goes", "again",
    "did", "say", "said", "this", "that", "step", "here", "what's", "what", "amount", "total", "all", "altogether", "take", "takes", "want", "now", "on", "call", "called", "can", "tell",
])

private func question(_ all: [String], _ kitchen: Kitchen) -> Wish? {
    guard let recipe = kitchen.open else { return nil }
    let set = Set(all), lines = recipe.lines, current = lines.firstIndex { $0.step == kitchen.step && $0.step != nil }
    func found(_ isAnswer: (Recipe.Line) -> Bool) -> Wish? {
        let numbers = lines.indices.filter { isAnswer(lines[$0]) }.map { $0 + 1 }
        return numbers.isEmpty ? nil : Wish(kind: .question, lines: numbers)
    }
    if all.starts(with: ["how", "much"]) || all.starts(with: ["how", "many"]) {
        let things = Set(all.filter { !aroundThings.contains($0) }.map(stem))
        if !things.isDisjoint(with: ["people", "serving", "person", "portion", "serve"]), recipe.serves != nil { return Wish(kind: .question, lines: [1]) }
        // "Step 3 of 5" says how many there are, and how many are left.
        if set.contains("steps") { return Wish(kind: .again) }
        guard !things.isEmpty else { return nil }
        func names(_ line: Recipe.Line) -> Bool { things.isSubset(of: Set(words(line.text).map(stem))) }
        // The amount stands with the ingredients. Only without one there is a step worth reading.
        return found { $0.isIngredient && names($0) } ?? found { $0.step != nil && names($0) && $0.text.contains(where: \.isNumber) }
    }
    if set.contains("temperature") || set.contains("degrees") || all.starts(with: ["how", "hot"]) {
        func isHot(_ line: Recipe.Line) -> Bool { line.text.range(of: #"\d\s*(°|º|degrees|[CF]\b)|gas mark"#, options: [.regularExpression]) != nil }
        if let current, isHot(lines[current]) { return Wish(kind: .question, lines: [current + 1]) }
        return found(isHot)
    }
    if all.starts(with: ["how", "long"]), let current, !durations(words(lines[current].text)).isEmpty,
       set.isSubset(of: ["how", "long", "for", "does", "do", "i", "we", "it", "this", "take", "step", "should", "is", "that", "the", "need", "to", "must"]) {
        return Wish(kind: .question, lines: [current + 1])
    }
    return nil
}

// MARK: Around the model

func situation(_ text: String, _ kitchen: Kitchen) -> Situation {
    Situation(said: text, titles: kitchen.recipes.map(\.title), step: kitchen.step, recipe: (kitchen.open?.lines ?? []).enumerated().map { "\($0.offset + 1): \($0.element.text)" })
}

/// Keeps of a model's choice only what really exists. Lengths and step numbers come from the person's words, never from the model.
func checked(_ sorted: Sorted, _ text: String, _ kitchen: Kitchen) -> Wish {
    let all = core(words(text)), count = kitchen.open?.lines.count ?? 0
    switch sorted.kind {
    case .open: return Wish(kind: .open, recipes: kitchen.recipes.filter { $0.title.lowercased() == sorted.recipe?.lowercased() }.map(\.id))
    case .question:
        var seen = Set<Int>()
        return Wish(kind: .question, lines: sorted.lines.filter { (1 ... max(count, 1)).contains($0) && $0 <= count && seen.insert($0).inserted })
    case .startTimer:
        let times = durations(all)
        return Wish(kind: .startTimer, seconds: times.count == 1 ? times[0].seconds : nil, label: label(all, without: times.first?.words))
    case .stopTimer, .timeLeft: return Wish(kind: sorted.kind, label: label(all, without: nil))
    case .goTo:
        let steps = all.indices.compactMap { index in ordinals.firstIndex(of: all[index]).map { $0 + 1 } ?? number(all, at: index).map { Int($0.value) } }
        return steps.count == 1 ? Wish(kind: .goTo, step: steps[0]) : Wish(kind: .unclear)
    // Long talk that isn't for the helper, such as a guest or the radio, gets no answer at all.
    case .unclear: return Wish(kind: all.count > 8 ? .quiet : .unclear)
    default: return Wish(kind: sorted.kind)
    }
}

/// When the model can't be used or fails. A question is then answered with "not found", and never with a guess.
func withoutModel(_ text: String) -> Wish {
    let first = core(words(text)).first ?? ""
    return ["how", "what", "what's", "when", "which", "do", "does", "can", "is", "are", "should", "why", "where"].contains(first) ? Wish(kind: .question, lines: [-1]) : Wish(kind: .unclear)
}
