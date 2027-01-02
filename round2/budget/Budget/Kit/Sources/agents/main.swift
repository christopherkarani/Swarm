import BudgetKit
import Foundation
import Swarm
import SwarmCommands

// For checks and runs on this machine, with a book of its own. The app has its World in App/World.swift.
// There is no cloud model here: this data may go nowhere. `run sort_spending` needs `--scripted`.
struct NoModel: Model {
    let reach = Reach.nowhere
    func reply(to request: ModelRequest) async throws -> ModelReply { throw ModelError.refused("Apple's model is only on the phone. Use --scripted") }
}

let keeper = Keeper(URL(fileURLWithPath: ".swarm/book.json"), currency: "USD")
let here = try World("this machine", models: [.small: NoModel(), .standard: NoModel()], store: FileStore(URL(fileURLWithPath: ".swarm/runs"))).keeping(keeper)

// `check` also looks at the App Intents in the app.
await Commands(here, agents: [budgetReview, logSpending, changeBudget, sortSpending], sources: URL(fileURLWithPath: "..")).main()
