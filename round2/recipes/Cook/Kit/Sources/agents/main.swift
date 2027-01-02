import CookKit
import Foundation
import Swarm
import SwarmCommands

// For checks, and to type to the agent: swift run agents chat cook_along "next". The app has its own World, in App/World.swift.
let kitchen = try KitchenStore(URL(fileURLWithPath: ".swarm/kitchen"))
if await kitchen.recipes.isEmpty { try await kitchen.save(.sample) }
let claude = SteadyModel(Claude(apiKey: ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"] ?? ""))
let here = try World("this machine", models: [.standard: claude], store: FileStore(URL(fileURLWithPath: ".swarm/runs"))).cooking(with: kitchen)

// `check` also looks at the App Intents in the app.
await Commands(here, agents: [cookAlong], sources: URL(fileURLWithPath: "..")).main()
