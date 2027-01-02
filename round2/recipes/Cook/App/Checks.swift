import CookKit
import Foundation
import Swarm
import SwarmApple
import SwarmTesting

/// Run on the device when the app starts with `--check`. They use the real model, and no microphone.
let checks: [DeviceCheck] = [
    DeviceCheck("answers a question from the recipe") { try await asked("Which fat do I fry them in?") { $0.contains("butter") } },
    DeviceCheck("doesn't make up an amount") { try await asked("How much vanilla do I need?") { $0 == "The recipe doesn't say." } },
    DeviceCheck("goes on in other words") { try await asked("I did that, tell me what comes after it") { $0.hasPrefix("Step 2") } },
]

private func asked(_ text: String, _ isRight: (String) -> Bool) async throws -> Bool {
    let kitchen = try KitchenStore(URL.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    try await kitchen.save(.sample)
    try await kitchen.go(to: Place(recipe: Recipe.sample.id, step: 1))
    let talk = Talk(with: cookAlong, in: World("check", models: [.standard: OnDevice()]).cooking(with: kitchen))
    let answer = try await talk.says(text) ?? ""
    guard isRight(answer) else { throw Failure(problem: "It said: \(answer)") }
    return true
}
