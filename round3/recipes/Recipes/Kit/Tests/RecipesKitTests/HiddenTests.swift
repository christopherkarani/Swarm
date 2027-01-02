import Foundation
@testable import RecipesKit
import Swarm
import SwarmTesting
import Testing

private actor NoAlarms: Alarms { func set(_ timer: KitchenTimer) -> Bool { true }; func cancel(_ timer: KitchenTimer) {} }

@Suite(.timeLimit(.minutes(1))) struct HiddenTests {
    private let stew = "Bean stew\nServes 4\nIngredients\n- 400 g beans\n- 30 g butter\n- 1 onion\nMethod\n1. Fry the onion in the butter.\n2. Add the beans and cook for 25 minutes.\n3. Rest for a while, then serve."
    private let none = Scripted(reach: .nowhere) { _ in .answer(FoundLines(numbers: [])) }
    private func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    private func talk(_ kitchen: Kitchen, _ model: Scripted? = nil) -> Talk { Talk(with: cook, in: cookingWorld("h", kitchen, model: model ?? none, alarms: NoAlarms())) }

    @Test func placesOutliveTheApp() async throws {
        let place = folder()
        var kitchen = Kitchen(folder: place)
        let recipe = try await kitchen.add(stew)
        #expect(recipe.steps.count == 3 && recipe.ingredients.count == 3)
        try await kitchen.open(recipe.id)
        var talk = talk(kitchen)
        #expect(try await talk.says("next")?.contains("25 minutes") == true)
        kitchen = Kitchen(folder: place)
        talk = self.talk(kitchen)
        #expect(try await talk.says("repeat")?.contains("25 minutes") == true)
        #expect(try await talk.says("go back")?.contains("Fry the onion") == true)
        #expect(try await talk.says("go back") != nil)
        #expect(try await talk.says("next")?.contains("25 minutes") == true)
        #expect(try await talk.says("next")?.contains("then serve") == true)
        #expect(try await talk.says("next") != nil)
        #expect(try await talk.says("go back") != nil)
    }
    @Test func amountsComeFromTheRecipeOnly() async throws {
        let kitchen = Kitchen(folder: folder())
        try await kitchen.open(kitchen.add(stew).id)
        let talk = talk(kitchen, Scripted(reach: .nowhere) { _ in .answer(FoundLines(numbers: [99])) })
        #expect(try await talk.says("How much butter?")?.contains("30") == true)
        let sugar = try await talk.says("How much sugar do I need?") ?? ""
        #expect(!sugar.contains { $0.isNumber }, "\(sugar)")
    }
    @Test func timersByVoice() async throws {
        let kitchen = Kitchen(folder: folder()), _ = try await kitchen.open(kitchen.add(stew).id)
        let talk = talk(kitchen)
        try await talk.says("set a timer for 7 minutes")
        #expect(try await kitchen.timers().map(\.seconds) == [420])
        try await talk.says("set a timer for an hour and a half")
        #expect(try await kitchen.timers().contains { $0.seconds == 5400 })
    }
    @Test func interruptingWorks() async throws {
        let person = VoiceStandIn(wordSeconds: 0.05), kitchen = Kitchen(folder: folder())
        try await kitchen.open(kitchen.add(stew).id)
        let ears = Headset(ears: person, mouth: person)
        let voice = VoiceChat(cookingWorld("h", kitchen, model: none, alarms: NoAlarms()).chat("k", with: cook), ears: ears, mouth: ears)
        let running = Task { for try await _ in voice.start() {} }
        defer { running.cancel() }
        person.says("next")
        try await person.waits(for: "Add the")
        person.says("go back")
        try await person.waits(for: "Fry the onion")
        #expect(try await kitchen.current().shown == 1)
        #expect(!person.spoken.joined(separator: " ").contains("25 minutes"))
    }
}
