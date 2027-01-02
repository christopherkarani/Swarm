@testable import CookKit
import Foundation
import Swarm
import SwarmTesting
import Testing

/// Spoken, without a microphone.
@Suite struct Speaking {
    private func talking(_ kitchen: KitchenStore, _ person: VoiceStandIn, opening: String? = nil, _ body: (KitchenVoice) async throws -> Void) async throws {
        let world = World("test", models: [.standard: SteadyModel(noModel)]).cooking(with: kitchen)
        let voice = KitchenVoice(ears: person, mouth: person, opening: { opening })
        let chat = VoiceChat(world.chat("kitchen", with: cookAlong), ears: voice, mouth: voice)
        let running = Task { for try await _ in chat.start() {} }
        let bell = Task { try await ringing(kitchen, voice, every: 0.5) }
        defer { running.cancel(); bell.cancel() }
        try await body(voice)
    }

    private func open(_ recipe: Recipe, at step: Int) async throws -> KitchenStore {
        let kitchen = try await store([recipe])
        try await kitchen.go(to: Place(recipe: recipe.id, step: step))
        return kitchen
    }

    @Test(.timeLimit(.minutes(1))) func cooksByVoice() async throws {
        let person = VoiceStandIn()
        try await talking(try await open(.sample, at: 2), person, opening: "Pancakes.") { _ in
            try await person.waits(for: "Pancakes.")
            person.says("next")
            try await person.waits(for: "Let the batter rest for 20 minutes.")
            person.says("how much butter")
            try await person.waits(for: "50 grams butter and 1 teaspoon butter for the pan.")
            person.says("go on")
            try await person.waits(for: "Step 4 of 5.")
        }
    }

    /// The step that is read has the word "next" in it, and "add the tomatoes".
    @Test(.timeLimit(.minutes(1)), arguments: [("next", "Step 3 of 3"), ("stop", ""), ("how much tomatoes", "1 kilogram tomatoes")])
    func isInterrupted(_ said: String, _ answer: String) async throws {
        let person = VoiceStandIn(wordSeconds: 0.05), kitchen = try await open(soup, at: 1)
        try await talking(kitchen, person) { _ in
            person.says("next")
            try await person.waits(for: "Next, add the")
            person.says(said)
            if !answer.isEmpty { try await person.waits(for: answer) }
            try await Task.sleep(for: .milliseconds(900))
            #expect(!person.spoken.joined(separator: " ").contains("40 minutes"), "\(person.spoken)")
            #expect(await kitchen.look().step == (said == "next" ? 3 : 2))
        }
    }

    @Test(.timeLimit(.minutes(1))) func doesNotObeyItself() async throws {
        let person = VoiceStandIn(), kitchen = try await open(soup, at: 1)
        person.hearsItself()
        try await talking(kitchen, person) { _ in
            person.says("next")
            try await person.waits(for: "40 minutes.")
            try await Task.sleep(for: .milliseconds(300))
            #expect(await kitchen.look().step == 2)
            #expect(person.spoken.count == 2, "\(person.spoken)")
        }
    }

    @Test(.timeLimit(.minutes(1))) func callsOutATimerUntilSomeoneAnswers() async throws {
        let person = VoiceStandIn(), kitchen = try await open(soup, at: 1)
        try await talking(kitchen, person) { _ in
            person.says("set a timer for one second for the eggs")
            try await person.waits(for: "1 second for eggs, starting now.")
            try await person.waits(for: "Time's up: eggs. Time's up: eggs.")
            person.says("thanks")
            for _ in 0 ..< 100 where await !kitchen.look().timers.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
            let count = person.spoken.count
            try await Task.sleep(for: .milliseconds(800))
            #expect(person.spoken.count == count, "\(person.spoken)")
        }
    }

    @Test(.timeLimit(.minutes(1))) func aTimerWaitsForTheStepToBeRead() async throws {
        let person = VoiceStandIn(wordSeconds: 0.05), kitchen = try await open(soup, at: 1)
        try await talking(kitchen, person) { _ in
            person.says("next")
            try await person.waits(for: "Next, add")
            try await kitchen.start(NewTimer(label: "eggs", seconds: 0))
            try await person.waits(for: "40 minutes. Time's up: eggs.")
        }
    }

    /// Why `KitchenVoice` is there. If this fails, Swarm's own voice hears such a word, and a part of `KitchenVoice` can go.
    @Test(.timeLimit(.minutes(1))) func swarmAloneMissesAWordThatItJustRead() async throws {
        let person = VoiceStandIn(wordSeconds: 0.05), kitchen = try await open(soup, at: 1)
        let world = World("test", models: [.standard: noModel]).cooking(with: kitchen)
        let chat = VoiceChat(world.chat("kitchen", with: cookAlong), ears: person, mouth: person)
        let running = Task { for try await _ in chat.start() {} }
        defer { running.cancel() }
        person.says("next")
        try await person.waits(for: "Next, add the")
        person.says("next")
        try await person.waits(for: "40 minutes.")
        #expect(await kitchen.look().step == 2)
    }
}
