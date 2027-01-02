import Foundation
import RecipesKit
import Swarm
import SwarmCommands

#if canImport(FoundationModels)
import SwarmApple
let model: any Model = OnDevice()
#else
/// Recipes stay on the device, so there is no cloud model to fall back to. Commands work without one.
struct NoModel: Model {
    let reach = Reach.nowhere
    func reply(to request: ModelRequest) async throws -> ModelReply { throw ModelError.refused("There is no model on this machine") }
}
let model: any Model = NoModel()
#endif

struct NoBell: Bell {
    func ring(_ timer: CookTimer) async -> Bool { false }
    func cancel(_ timer: CookTimer) async {}
}

// For checks, and to type to the agent: swift run agents chat cook_helper. The app has its own World, in App/World.swift.
let folder = URL(fileURLWithPath: ".swarm")
let kitchen = Kitchen(file: folder.appendingPathComponent("kitchen.json"))
if let text = ProcessInfo.processInfo.environment["RECIPE"], let recipe = Recipe(pasted: text, id: "typed") {
    try await kitchen.save(recipe)
    try await kitchen.open("typed")
}
let here = try World("this machine", models: [.standard: QuickModel(model)], store: FileStore(folder.appendingPathComponent("runs")))
    .cooking(in: kitchen, bell: NoBell())

// `check` also looks at the App Intents in the app.
await Commands(here, agents: [cookHelper], sources: URL(fileURLWithPath: "..")).main()
