import BudgetKit
import Foundation
import Swarm
import SwarmCommands

#if canImport(FoundationModels)
import SwarmApple
let model: any Model = OnDevice().failingAtOnce()
#else
// Also on this machine: the names of purchases and categories go nowhere else.
let model: any Model = OpenAICompatible(url: URL(string: "http://localhost:11434/v1/chat/completions")!, model: "qwen3").failingAtOnce()
#endif

// For checks and runs in Terminal, with a book of its own. The app has its World in App/World.swift.
let folder = URL(fileURLWithPath: ".swarm")
let here = try budgetWorld("this machine", model: model, store: FileStore(folder.appendingPathComponent("runs")),
                           book: BookFile(folder.appendingPathComponent("book.json"), currency: Currency("EUR")))

// `check` also looks at the App Intents in the app.
await Commands(here, agents: [budgetReview, changeBudgets, suggestCategory], sources: URL(fileURLWithPath: "..")).main()
