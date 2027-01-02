import Foundation
import Swarm

// Every tool stays on the phone, and what the recipe says can't reach a model outside it.
public let walk = Tool<Order, String>("walk", "Moves the person's place in the recipe, and gives the step that is there.", does: .changes, sends: .nowhere, resultMayReach: .nowhere, afterCrash: .sendAgain)
public let setTimer = Tool<Order, String>("set_timer", "Sets a kitchen timer.", does: .changes, sends: .nowhere, resultMayReach: .nowhere, afterCrash: .sendAgain)
public let cancelTimer = Tool<Order, String>("cancel_timer", "Cancels a kitchen timer.", does: .changes, sends: .nowhere, resultMayReach: .nowhere, afterCrash: .sendAgain)
public let timeLeft = Tool<Nothing, String>("time_left", "How long the timers still run.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
public let readPage = Tool<Nothing, Page>("read_page", "The open recipe.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)

/// Finds the lines of the recipe that answer a question. The model only points at lines. It never writes an amount.
public let findInRecipe = #Agent("find_in_recipe", "Answers a question with the recipe's own lines.") { (question: String) in
    let page = try await readPage()
    let found = linesAbout(question, page)
    if !found.isEmpty { return readOut(found) }
    return try await attempt {
        let picked = try await ask("Which lines of this recipe answer the question? Give their numbers, at most three. Give none if no line answers it.", about: numberedLines(page, question), as: Picked.self)
        return readOut(pickedLines(picked, page))
    } otherwise: {
        return notFoundText
    }
}

/// Reads a recipe to someone who cooks. Commands are understood by ordinary code, so they work without a model.
public let cookHelper = #Agent("cook_helper", "Reads a recipe step by step, and keeps timers.") { (message: Message) in
    let said = try await collect(ordersIn(message.text)) { order in
        switch order.kind {
        case .walk, .goTo, .pause, .goOn: return try await walk(order)
        case .timer: return try await setTimer(order)
        case .cancelTimer: return try await cancelTimer(order)
        case .timeLeft: return try await timeLeft()
        case .ingredients: return ingredientsOf(try await readPage())
        case .help: return helpText
        case .nothing: return ""
        case .question: return try await findInRecipe(order.text)
        }
    }
    return allSaid(said)
}
