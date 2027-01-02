import Foundation
import Swarm

// What happens and what is said. All of it is made of fixed sentences and the recipe's own lines.

/// Decides from a wish. The same wish in the same kitchen always does the same.
func decide(_ wish: Wish, _ kitchen: Kitchen) -> Plan {
    let rung = kitchen.timers.filter { $0.secondsLeft <= 0 && $0.rang > 0 }
    var plan = answer(wish, kitchen, rung)
    if let move = wish.thenMove {
        let second = answer(Wish(kind: move), kitchen, rung)
        plan.goTo = second.goTo
        if second.goTo == nil { plan.say += " " + second.say }
    }
    // Whoever speaks has heard the timer that rang.
    plan.stop += rung.map(\.id).filter { !plan.stop.contains($0) }
    return plan
}

private func answer(_ wish: Wish, _ kitchen: Kitchen, _ rung: [KitchenTimer]) -> Plan {
    switch wish.kind {
    case .quiet: return Plan(say: "")
    case .help: return Plan(say: "I read one step at a time. You can move on or go back, hear a step twice, ask how much of something you need, or have me set a timer.")
    case .recipes: return Plan(say: titles(kitchen))
    case .startTimer: return start(wish, kitchen)
    case .stopTimer: return stop(wish, kitchen, rung)
    case .timeLeft: return Plan(say: timeLeft(wish, kitchen))
    case .open:
        let found = kitchen.recipes.filter { wish.recipes.contains($0.id) }
        if found.isEmpty { return Plan(say: "I don't have that recipe. \(titles(kitchen))") }
        if found.count > 1 { return Plan(say: "Which one: \(listed(found.map(\.title), "or"))?") }
        return Plan(goTo: Place(recipe: found[0].id, step: found[0].step ?? 0), say: found[0].title + ".")
    case .next, .back, .again, .goTo, .startOver, .ingredients, .question, .unclear: break
    }
    guard let recipe = kitchen.open else {
        return Plan(say: wish.kind == .unclear ? "Sorry, I didn't get that." : "No recipe is open. \(titles(kitchen))")
    }
    let last = recipe.steps.count, step = kitchen.step
    func go(_ step: Int, _ say: String = "") -> Plan { Plan(goTo: Place(recipe: recipe.id, step: step), say: say) }
    switch wish.kind {
    case .next: return step >= last ? Plan(say: "That was the last step. Enjoy your meal.") : go(step + 1)
    case .back:
        if step <= 1 { return go(min(step, 1), step == 1 ? "This is where it begins." : "") }
        return go(step - 1)
    case .startOver: return go(1)
    case .goTo:
        guard let wanted = wish.step, (1 ... last).contains(wanted) else { return Plan(say: "This recipe has \(last) step\(last == 1 ? "" : "s").") }
        return go(wanted)
    case .again: return Plan(say: reading(kitchen))
    case .ingredients:
        return Plan(say: recipe.ingredients.isEmpty ? "The recipe doesn't list any ingredients." : "You need \(listed(recipe.ingredients.map(speakable), "and")).")
    case .question:
        if wish.lines == [-1] { return Plan(say: "I couldn't find that in the recipe.") }
        return Plan(say: quoted(wish.lines, recipe))
    default: return Plan(say: "Sorry, I didn't get that.")
    }
}

/// The recipe's own lines, word for word.
private func quoted(_ numbers: [Int], _ recipe: Recipe) -> String {
    let lines = numbers.compactMap { recipe.lines.indices.contains($0 - 1) ? recipe.lines[$0 - 1] : nil }
    guard !lines.isEmpty else { return "The recipe doesn't say." }
    let ingredients = lines.filter(\.isIngredient).map { speakable($0.text) }
    let others = lines.filter { !$0.isIngredient }.prefix(3).map { line in (line.step.map { "Step \($0) says: " } ?? "") + sentence(speakable(line.text)) }
    return ((ingredients.isEmpty ? [] : [sentence(listed(ingredients, "and"))]) + others).joined(separator: " ")
}

/// What is said after moving: the step they are at now.
func arrived(_ kitchen: Kitchen, _ before: String) -> String { [before, reading(kitchen)].filter { !$0.isEmpty }.joined(separator: " ") }

/// The step they are at, or the start of the recipe.
public func reading(_ kitchen: Kitchen) -> String {
    guard let recipe = kitchen.open else { return "No recipe is open. \(titles(kitchen))" }
    guard kitchen.step > 0, recipe.steps.indices.contains(kitchen.step - 1) else {
        let things = recipe.ingredients.count, steps = recipe.steps.count
        return "It has \(things) ingredient\(things == 1 ? "" : "s") and \(steps) step\(steps == 1 ? "" : "s"). Shall we begin?"
    }
    let isLast = kitchen.step == recipe.steps.count && recipe.steps.count > 1
    return "Step \(kitchen.step) of \(recipe.steps.count)\(isLast ? ", the last one" : ""). \(sentence(speakable(recipe.steps[kitchen.step - 1])))"
}

/// The first thing it says when it begins to listen.
public func greeting(_ kitchen: Kitchen) -> String { kitchen.open.map { "\($0.title). \(reading(kitchen))" } ?? titles(kitchen) }

private func titles(_ kitchen: Kitchen) -> String {
    guard !kitchen.recipes.isEmpty else { return "You have no recipes yet. Add one on the screen." }
    let all = kitchen.recipes.prefix(8).map(\.title), more = kitchen.recipes.count - all.count
    return "You have \(listed(all + (more > 0 ? ["\(more) more"] : []), "and")). Which one shall we cook?"
}

// MARK: Timers

private func start(_ wish: Wish, _ kitchen: Kitchen) -> Plan {
    var seconds = wish.seconds
    if seconds == nil, let recipe = kitchen.open, recipe.steps.indices.contains(kitchen.step - 1) {
        var found: [Int] = []
        for time in durations(words(recipe.steps[kitchen.step - 1])) where !found.contains(time.seconds) { found.append(time.seconds) }
        if found.count > 1 { return Plan(say: "This step has \(listed(found.map(spoken(seconds:)), "and")). Which one?") }
        seconds = found.first
    }
    guard let seconds else { return Plan(say: "For how long?") }
    let label = wish.label ?? (kitchen.open != nil && kitchen.step > 0 ? "step \(kitchen.step)" : "your timer")
    return Plan(start: NewTimer(label: label, seconds: seconds), say: wish.label == nil ? "\(spoken(seconds: seconds)), starting now." : "\(spoken(seconds: seconds)) for \(label), starting now.")
}

/// The running timers that fit a name. A name that fits none gives none.
private func named(_ label: String?, _ timers: [KitchenTimer]) -> [KitchenTimer] {
    guard let label else { return timers }
    let wanted = Set(words(label).map(stem))
    return timers.filter { wanted.isSubset(of: Set(words($0.label).map(stem))) }
}

private func stop(_ wish: Wish, _ kitchen: Kitchen, _ rung: [KitchenTimer]) -> Plan {
    // "Stop the timer" while one rings means that one, and leaves the others alone.
    if wish.label == nil, !rung.isEmpty { return Plan(say: "Okay.") }
    let running = kitchen.timers.filter { $0.secondsLeft > 0 }
    if running.isEmpty { return Plan(say: "No timer is running.") }
    let isAll = wish.label.map { ["all", "every", "both"].contains($0) } == true
    let found = isAll ? running : named(wish.label, running)
    if found.isEmpty { return Plan(say: "I don't have that timer. \(all(running))") }
    if found.count > 1, !isAll { return Plan(say: "Say which one to stop. \(all(found))") }
    return Plan(stop: found.map(\.id), say: found.count == 1 ? "Stopped the timer for \(found[0].label)." : "Stopped \(found.count) timers.")
}

private func timeLeft(_ wish: Wish, _ kitchen: Kitchen) -> String {
    let running = kitchen.timers.filter { $0.secondsLeft > 0 }.sorted { $0.ends < $1.ends }
    guard !running.isEmpty else { return "No timer is running." }
    let found = named(wish.label, running)
    return all(found.isEmpty ? running : found)
}

private func all(_ timers: [KitchenTimer]) -> String { timers.map { "\(spoken(seconds: $0.secondsLeft)) left for \($0.label)." }.joined(separator: " ") }

/// What is called out when a timer ends. It says so if that was while the app was closed.
public func timesUp(_ timer: KitchenTimer) -> String {
    timer.rang == 0 && timer.secondsLeft < -60 ? "Time was up \(spoken(seconds: -timer.secondsLeft / 60 * 60)) ago: \(timer.label)." : "Time's up: \(timer.label)."
}

// MARK: Words for the ear

private func sentence(_ text: String) -> String { text.last.map { ".!?".contains($0) } == true ? text : text + "." }

/// Writes out the short forms that a voice would spell.
func speakable(_ text: String) -> String {
    var text = text
    let forms = [("tbsps?", "tablespoon"), ("tsps?", "teaspoon"), ("g", "gram"), ("kg", "kilogram"), ("ml", "millilitre"), ("l", "litre"), ("oz", "ounce"), ("lbs?", "pound"), ("mins?", "minute"), ("hrs?", "hour"), ("cm", "centimetre")]
    for (short, long) in forms {
        text = text.replacingOccurrences(of: #"(?<![\d./])(1|[¼½¾]|1/2|1/4|3/4)\s*\#(short)\b(\.(?=\s+[a-z]))?(?=[\s.,)]|$)"#, with: "$1 \(long)", options: [.regularExpression])
        text = text.replacingOccurrences(of: #"(\d|[¼½¾])\s*\#(short)\b(\.(?=\s+[a-z]))?(?=[\s.,)]|$)"#, with: "$1 \(long)s", options: [.regularExpression])
    }
    text = text.replacingOccurrences(of: #"\s*[°º]\s*C\b"#, with: " degrees Celsius", options: .regularExpression)
    text = text.replacingOccurrences(of: #"\s*[°º]\s*F\b"#, with: " degrees Fahrenheit", options: .regularExpression)
    return text.replacingOccurrences(of: #"(\d)\s*[-–]\s*(\d)"#, with: "$1 to $2", options: .regularExpression)
}
