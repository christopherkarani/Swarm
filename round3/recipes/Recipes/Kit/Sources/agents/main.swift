import Foundation
import RecipesKit
import Swarm
import SwarmCommands

#if canImport(FoundationModels)
import SwarmApple
let model: any Model = OnDevice()
#else
/// Recipes may not go to a cloud model, and there is none on this machine. Everything but free questions works without one.
struct NoModel: Model {
    var reach: Reach { .nowhere }
    func reply(to request: ModelRequest) async throws -> ModelReply { throw ModelError.refused("There is no model on this machine") }
}
let model: any Model = NoModel()
#endif

struct NoAlarms: Alarms {
    func set(_ timer: KitchenTimer) async -> Bool { true }
    func cancel(_ timer: KitchenTimer) async {}
}

// For checks, and to type to the agent: swift run agents chat cook "next". The app has its own World, in App/World.swift.
let folder = URL(fileURLWithPath: ".swarm")
let kitchen = Kitchen(folder: folder)
if try await kitchen.recipes().isEmpty {
    try await kitchen.open(kitchen.add("Porridge\nIngredients\n50 g oats\n250 ml milk\nMethod\n1. Stir the oats into the milk.\n2. Simmer for 5 minutes.\n3. Eat.").id)
}
let here = try cookingWorld("this machine", kitchen, model: model, alarms: NoAlarms(), store: FileStore(folder.appendingPathComponent("runs")))

// `check` also looks at the App Intents in the app.
await Commands(here, agents: [cook], sources: URL(fileURLWithPath: "..")).main()
