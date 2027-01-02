import Foundation
import Swarm

// What is said out loud. Everything about the food is quoted from the recipe.

public func sayPlace(_ place: Place) -> String {
    let step = "Step \(place.step) of \(place.count). \(place.text)"
    let text = switch place.news {
    case .here: step
    case .started: "\(place.title). You can ask for the ingredients at any time. \(step)"
    case .resumed: "\(place.title). We were here. \(step)"
    case .atFirst: "This is where it begins. \(step)"
    case .atEnd: "That was the last of the \(place.count) steps. Enjoy your meal."
    case .noSuchStep: "This recipe has \(place.count) steps. We are at step \(place.step)."
    }
    return withoutCommands(text)
}

public func sayIngredients(_ recipe: Recipe) -> String {
    guard !recipe.ingredients.isEmpty else { return "The recipe has no list of ingredients." }
    return withoutCommands("You need: " + recipe.ingredients.map(withStop).joined(separator: " "))
}

/// Recipes say "Repeat." and "Set a timer for 5 minutes." A microphone that hears the phone say that would take it for the person.
/// Joined to the sentence before, it is no command any more, and every word is still said.
func withoutCommands(_ text: String) -> String {
    var all: [String] = []
    for sentence in Recipe.sentences(text) {
        if let last = all.last, understand(sentence).kind != .question {
            all[all.count - 1] = last.trimmingCharacters(in: CharacterSet(charactersIn: ".!?")) + ", " + sentence
        } else { all.append(sentence) }
    }
    return all.joined(separator: " ")
}

private func withStop(_ line: String) -> String { line.last.map { ".!?:".contains($0) } == true ? line : line + "." }

// MARK: Questions

/// Answers "how much flour?" by looking for the word, without a model. Nil when it is another kind of question.
public func findAmount(_ question: String, _ recipe: Recipe) -> String? {
    let all = words(question)
    let openings = [["how", "much"], ["how", "many"], ["what", "amount"], ["do", "i", "need"], ["do", "we", "need"], ["is", "there"], ["are", "there"]]
    guard let start = all.indices.first(where: { index in openings.contains { all[index...].starts(with: $0) } }), start < 4 else { return nil }
    let times: Set<String> = ["time", "minute", "minutes", "hour", "hours", "second", "seconds", "long", "longer", "degrees", "temperature", "step", "steps", "heat"]
    guard times.isDisjoint(with: all) else { return nil }
    let scaling: Set<String> = ["people", "persons", "person", "servings", "serving", "portions", "double", "doubled", "triple", "twice", "half", "halve", "batch", "batches", "instead"]
    let others: Set<String> = [
        "how", "much", "many", "what", "amount", "do", "does", "did", "i", "we", "you", "need", "needs", "needed", "of", "in", "it", "this", "that", "for", "recipe", "is", "are", "there", "to", "should", "use",
        "add", "put", "go", "goes", "into", "total", "again", "have", "a", "an", "the", "and", "or", "me", "my", "any", "was", "were", "take", "takes", "call", "calls", "say", "says", "said", "will", "would", "be",
        "if", "make", "made", "making", "want", "please", "altogether", "okay", "ok", "so", "with", "on", "at", "used", "some", "them", "can", "could", "tell",
        "cup", "cups", "gram", "grams", "g", "kg", "kilo", "kilos", "ml", "liter", "liters", "litre", "litres", "ounce", "ounces", "oz", "pound", "pounds", "tablespoon", "tablespoons", "teaspoon", "teaspoons",
        "tbsp", "tsp", "pinch", "pinches",
    ]
    let isScaled = all[start...].contains { scaling.contains($0) }
    let topic = all[(start + 1)...].filter { !others.contains($0) && !scaling.contains($0) && $0.first?.isNumber != true && wordNumber($0) == nil }
    guard !topic.isEmpty else { return nil }

    let roots = Set(topic.map(root)), name = topic.joined(separator: " ")
    let later = isScaled ? " That is for the recipe as it is written. I don't work out other amounts." : ""
    for lines in [recipe.ingredients, recipe.steps.flatMap(Recipe.sentences), recipe.notes] {
        let whole = lines.filter { roots.isSubset(of: Set(words($0).map(root))) }
        if !whole.isEmpty { return withoutCommands(whole.prefix(3).map(withStop).joined(separator: " ") + later) }
    }
    // "Salt and pepper" can be on two lines.
    let some = recipe.ingredients.filter { !roots.isDisjoint(with: Set(words($0).map(root))) }
    let found = Set(some.flatMap(words).map(root))
    if !some.isEmpty {
        let lines = some.prefix(3).map(withStop).joined(separator: " ")
        return withoutCommands(roots.isSubset(of: found) ? lines + later : "The recipe doesn't mention \(name). The closest is: \(lines)")
    }
    return "The recipe doesn't mention \(name)."
}

private func wordNumber(_ word: String) -> Int? {
    ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "twelve"].firstIndex(of: word)
}

/// "Tomatoes" and "tomato" are the same.
private func root(_ word: String) -> String {
    if word.count > 4, word.hasSuffix("ies") { return word.dropLast(3) + "y" }
    if word.count > 4, word.hasSuffix("oes") { return String(word.dropLast(2)) }
    if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss") { return String(word.dropLast()) }
    return word
}

/// A question, and the recipe's lines with their numbers.
@Generable public struct Search {
    public var question: String
    public var lines: [String]
}

@Generable public struct FoundLines {
    /// The numbers of the lines that answer the question, at most 3. Empty when no line answers it.
    public var numbers: [Int]
}

public func search(_ question: String, _ recipe: Recipe) -> Search {
    Search(question: question, lines: recipe.lines.enumerated().map { "\($0.offset + 1): \($0.element)" })
}

/// Only numbers come from the model. The words are the recipe's.
public func quoteLines(_ found: FoundLines, _ recipe: Recipe) -> String {
    var seen = Set<Int>()
    let lines = found.numbers.filter { recipe.lines.indices.contains($0 - 1) && seen.insert($0).inserted }.prefix(3).map { withStop(recipe.lines[$0 - 1]) }
    return lines.isEmpty ? "The recipe doesn't say." : withoutCommands("The recipe says: " + lines.joined(separator: " "))
}

// MARK: Timers

public func saySet(_ timer: TimerSet) -> String {
    "Timer set for \(spoken(seconds: timer.seconds))\(timer.label.map { ", for \($0)" } ?? "")." + (timer.ringsWhenClosed ? "" : " Keep the app open, because notifications are off.")
}

public func sayTimers(_ timers: [TimerLeft]) -> String {
    guard !timers.isEmpty else { return "No timer is running." }
    return timers.map { "\(spoken(seconds: $0.left)) left on the \($0.name)." }.joined(separator: " ")
}

public func sayCancelled(_ cancelled: [String], _ timers: [TimerLeft]) -> String {
    if cancelled.count == 1 { return "I cancelled the \(cancelled[0])." }
    if cancelled.count > 1 { return "I cancelled \(cancelled.count) timers." }
    return timers.isEmpty ? "No timer is running." : "I can cancel the \(timers.map(\.name).joined(separator: ", or the ")). Tell me which one."
}
