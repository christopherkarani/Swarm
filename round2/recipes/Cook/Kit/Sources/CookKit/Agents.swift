import Swarm

public let lookAround = Tool<Nothing, Kitchen>("look_around", "The open recipe, the step they are at, and the timers.", does: .reads, sends: .nowhere)
/// Names the step to be at, and not "one further", so doing it twice does no harm.
public let goTo = Tool<Place, Kitchen>("go_to", "Opens a recipe at one step.", does: .changes, sends: .nowhere, afterCrash: .sendAgain)
/// Its code goes by the key of the change, so one wish makes one timer.
public let startTimer = Tool<NewTimer, Nothing>("start_timer", "Starts a kitchen timer.", does: .changes, sends: .nowhere, afterCrash: .sendAgain)
public let stopTimers = Tool<[String], Nothing>("stop_timers", "Stops these timers.", does: .changes, sends: .nowhere, afterCrash: .sendAgain)

/// Reads a recipe aloud, one step at a time.
///
/// Ordinary code understands the plain words and answers them at once. A model only sorts what is left, and points at lines of
/// the recipe. It never writes a word of what is said, so it can't make up an amount.
public let cookAlong = #Agent("cook_along", "Reads your recipes aloud while you cook, step by step, and keeps timers.") { (message: Message) in
    let kitchen = try await lookAround()
    let plain = understand(message.text, kitchen)
    let wish = try await attempt {
        if let plain { return plain }
        let sorted = try await ask("""
        Someone is cooking from a recipe, and said something. Choose what they want. Background talk that isn't meant for a cooking helper is `unclear`. \
        For a question about the recipe, choose `question` and give the numbers of the lines that answer it. \
        If no line answers it, give no numbers. Never pick a line that only comes close.
        """, about: situation(message.text, kitchen), as: Sorted.self)
        return checked(sorted, message.text, kitchen)
    } otherwise: {
        return withoutModel(message.text)
    }
    let plan = decide(wish, kitchen)
    if !plan.stop.isEmpty { try await stopTimers(plan.stop) }
    if let timer = plan.start { try await startTimer(timer) }
    if let place = plan.goTo {
        let now = try await goTo(place)
        return arrived(now, plan.say)
    }
    return plan.say
}
