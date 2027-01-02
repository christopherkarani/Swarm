import Swarm

// None of this may reach a model in the cloud. `check` proves it.
public let move = Tool<Wish, Place>("move", "Goes to another step of the open recipe.", does: .changes, sends: .nowhere, resultMayReach: .nowhere)
public let readRecipe = Tool<Nothing, Recipe>("read_recipe", "The open recipe.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
public let setTimer = Tool<Wish, TimerSet>("set_timer", "Starts a timer.", does: .changes, sends: .nowhere, resultMayReach: .nowhere)
public let readTimers = Tool<Nothing, [TimerLeft]>("read_timers", "The timers that are running.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
public let cancelTimer = Tool<Wish, [String]>("cancel_timer", "Stops a timer. Gives the names of those that were stopped.", does: .changes, sends: .nowhere, resultMayReach: .nowhere)

/// Reads a recipe aloud, step by step. Commands and timers need no model. For a question, a model may only point at lines of
/// the recipe, and these are read out as they are.
public let cook = #Agent("cook", "Reads a recipe aloud, step by step, and keeps the timers.") { (message: Message) in
    let wish = understand(message.text)
    switch wish.kind {
    case .quiet:
        return ""
    case .ingredients:
        return sayIngredients(try await readRecipe())
    case .setTimer:
        if wish.number == 0 { return "For how long? Tell me again, with the minutes." }
        return saySet(try await setTimer(wish))
    case .readTimers:
        return sayTimers(try await readTimers())
    case .cancelTimer:
        let cancelled = try await cancelTimer(wish)
        return sayCancelled(cancelled, try await readTimers())
    case .question:
        let recipe = try await readRecipe()
        if let amount = findAmount(message.text, recipe) { return amount }
        return try await attempt {
            let found = try await ask("""
            Someone who is cooking asks a question. Which lines of the recipe answer it? Give their numbers, at most 3. \
            A line answers it only if the answer itself is written there. If no line does, give an empty list. Never guess.
            """, about: search(message.text, recipe), as: FoundLines.self, by: .small)
            return quoteLines(found, recipe)
        } otherwise: {
            return "I can't look that up right now."
        }
    default:
        return sayPlace(try await move(wish))
    }
}
