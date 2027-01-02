import Foundation
import RecipesKit
import Swarm
import SwarmApple
import SwarmTesting

private struct NoBell: Bell {
    func ring(_ timer: CookTimer) async -> Bool { true }
    func cancel(_ timer: CookTimer) async {}
}

private func testKitchen() async throws -> Kitchen {
    let kitchen = Kitchen(file: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json"))
    guard let recipe = Recipe(pasted: "Soup\nIngredients\n2 leeks\n1 1/2 cups stock\n30 g butter\nMethod\nMelt the butter.\nAdd the leeks.\nPour in the stock.\nSimmer for 12 minutes.", id: "soup") else { throw Failure(problem: "The recipe wasn't read") }
    try await kitchen.save(recipe)
    try await kitchen.open("soup")
    return kitchen
}

/// Run on the device when the app starts with `--check`. They use the real model, and no microphone.
let checks: [DeviceCheck] = [
    DeviceCheck("counts every next while it speaks") {
        let kitchen = try await testKitchen(), person = VoiceStandIn(wordSeconds: 0.1), quick = QuickModel(OnDevice())
        let world = World("check", models: [.standard: quick]).cooking(in: kitchen, bell: NoBell())
        let both = CookVoice(ears: person, mouth: person, model: quick)
        let voice = VoiceChat(world.chat("check", with: cookHelper), ears: both, mouth: both, words: cookWords)
        let talking = Task { for try await _ in voice.start() {} }
        defer { talking.cancel() }
        try await person.waits(for: "Melt")
        for _ in 1 ... 3 { person.says("next") }
        try await person.waits(for: "Step 4 of 4.")
        return try await kitchen.book().place == 3
    },
    DeviceCheck("the model points at a line") {
        let world = World("check", models: [.standard: OnDevice()]).cooking(in: try await testKitchen(), bell: NoBell())
        // No word of this is in the recipe.
        return try await world.start(cookHelper, Message("Which vegetable goes in?")).output?.contains("leeks") == true
    },
]
