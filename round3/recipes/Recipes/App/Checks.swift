import Foundation
import RecipesKit
import Swarm
import SwarmApple
import SwarmTesting

private struct NoAlarms: Alarms {
    func set(_ timer: KitchenTimer) async -> Bool { true }
    func cancel(_ timer: KitchenTimer) async {}
}

/// A chat about a small recipe, with the real model, in a folder of its own.
private func talk() async throws -> Talk {
    let kitchen = Kitchen(folder: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    try await kitchen.open(kitchen.add("""
    Flatbread
    Ingredients
    250 g flour
    150 ml water
    Method
    1. Mix the flour and the water.
    2. Bake at 220 degrees for 12 minutes.
    """).id)
    return Talk(with: cook, in: cookingWorld("check", kitchen, model: OnDevice(temperature: 0), alarms: NoAlarms()))
}

/// Run on the device when the app starts with `--check`. They use the real model, and no microphone.
let checks: [DeviceCheck] = [
    DeviceCheck("finds the line that answers a question") { try await talk().says("How hot should the oven be?")?.contains("220 degrees") == true },
    DeviceCheck("says when the recipe has no answer") { try await talk().says("Can I freeze what is left over?") == "The recipe doesn't say." },
    DeviceCheck("goes on without a model") { try await talk().says("next")?.hasPrefix("Step 2 of 2.") == true },
]
