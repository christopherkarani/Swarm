import BudgetKit
import Foundation
import Swarm
import SwarmCommands

#if canImport(FoundationModels)
import SwarmApple
let model: any Model = OnDevice()
#else
import SwarmTesting
// The book may not reach a cloud model, so there is none to try here. `run` takes `--scripted`.
let model: any Model = Scripted([], reach: .nowhere)
#endif

// For checks and runs in Terminal, with a book of its own. The app has its own World, in App/World.swift.
let here = try World("this machine", models: [.small: model, .standard: model], store: FileStore(URL(fileURLWithPath: ".swarm/runs")))
    .providing(BookStore(URL(fileURLWithPath: ".swarm/book.json"), newCurrency: "EUR"))

// `check` also looks at the App Intents in the app.
await Commands(here, agents: [budgetReview, setBudgets, suggestCategories], sources: URL(fileURLWithPath: "..")).main()
