import Foundation
@testable import RecipesKit
import Swarm
import SwarmTesting
import Testing

actor BellStandIn: Bell {
    private(set) var rings: [CookTimer] = [], cancelled: [CookTimer] = []
    func ring(_ timer: CookTimer) -> Bool { rings.append(timer); return true }
    func cancel(_ timer: CookTimer) { cancelled.append(timer) }
}

private final class Clock: Sendable {
    private let moved = LockedDouble()
    func advance(_ seconds: Double) { moved.add(seconds) }
    var now: Date { Date().addingTimeInterval(moved.value) }
}

private final class LockedDouble: @unchecked Sendable {
    private let lock = NSLock()
    private var number = 0.0
    var value: Double { lock.withLock { number } }
    func add(_ more: Double) { lock.withLock { number += more } }
}

/// Spoken, without a microphone. Runs are kept in files, as in the app.
@Suite(.timeLimit(.minutes(1))) struct VoiceTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let bell = BellStandIn(), clock = Clock()

    private func kitchen() -> Kitchen { Kitchen(file: folder.appendingPathComponent("kitchen.json")) { [clock] in clock.now } }

    /// Opens the app, cooks, and closes it.
    private func cooking(
        _ kitchen: Kitchen, _ model: Scripted = Scripted([], reach: .nowhere), echoes: Bool = false, wordSeconds: Double = 0.01,
        _ body: (VoiceStandIn, VoiceChat) async throws -> Void
    ) async throws {
        if try await kitchen.book().recipes.isEmpty {
            try await kitchen.save(#require(Recipe(pasted: pancakes, id: "pancakes")))
            try await kitchen.open("pancakes")
        }
        let person = VoiceStandIn(wordSeconds: wordSeconds), quick = QuickModel(model)
        if echoes { person.hearsItself() }
        let world = try World("test", models: [.standard: quick], store: FileStore(folder.appendingPathComponent("runs"))).cooking(in: kitchen, bell: bell)
        let chat = world.chat("cooking", with: cookHelper)
        try await chat.clear()
        try await kitchen.beginConversation()
        let both = CookVoice(ears: person, mouth: person, model: quick)
        let voice = VoiceChat(chat, ears: both, mouth: both, words: cookWords)
        let talking = Task { for try await _ in voice.start() {} }
        let announcing = Task { await kitchen.announceTimers(every: 0.02, bell: bell) { try await voice.say($0) } }
        try await body(person, voice)
        announcing.cancel()
        await voice.stop()
        talking.cancel()
    }

    private func place(_ kitchen: Kitchen) async throws -> Int { try await kitchen.book().place }

    private func waits(_ kitchen: Kitchen, for place: Int) async throws {
        for _ in 0 ..< 1000 where try await kitchen.book().place != place { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try await kitchen.book().place == place)
    }

    @Test func readsStepByStep() async throws {
        let kitchen = kitchen()
        try await cooking(kitchen) { person, _ in
            try await person.waits(for: "Step 1 of 5. Whisk the flour, eggs and milk until smooth, and let it rest for 10 minutes.")
            person.says("Next")
            try await person.waits(for: "Step 2 of 5. Melt the butter at 180 °C.")
            person.says("Go back")
            try await person.waits(for: "180 °C. Step 1 of 5. Whisk the flour, eggs and milk until smooth, and let it rest for 10 minutes.")
            person.says("Repeat")
            try await person.waits(for: "10 minutes. Step 1 of 5. Whisk")
            #expect(try await place(kitchen) == 0)
        }
    }

    @Test(arguments: [false, true]) func countsEveryNextWhileItSpeaks(echoes: Bool) async throws {
        let kitchen = kitchen()
        try await cooking(kitchen, echoes: echoes, wordSeconds: 0.05) { person, _ in
            try await person.waits(for: "Whisk the")
            person.says("next")
            person.says("next")
            person.says("next")
            try await waits(kitchen, for: 3)
            try await person.waits(for: "Turn it over")
            #expect(!person.spoken.joined(separator: " ").contains("minutes."))
            person.says("Go back.")
            try await waits(kitchen, for: 2)
            person.says("go back")
            person.says("next next")
            try await waits(kitchen, for: 3)
            try await person.waits(for: "before you go on.")
            try await Task.sleep(for: .milliseconds(300))
            #expect(try await place(kitchen) == 3)
        }
    }

    @Test func countsEveryTapOnNext() async throws {
        let kitchen = kitchen()
        try await cooking(kitchen, wordSeconds: 0.03) { person, voice in
            try await person.waits(for: "Whisk the")
            await withTaskGroup(of: Void.self) { group in for _ in 1 ... 3 { group.addTask { await voice.hear("next") } } }
            try await waits(kitchen, for: 3)
            try await person.waits(for: "before you go on.")
        }
    }

    @Test func staysInsideTheRecipe() async throws {
        let kitchen = kitchen()
        try await cooking(kitchen) { person, _ in
            person.says("go back")
            try await person.waits(for: "This is the first one. Step 1 of 5.")
            person.says("next next next next next next")
            try await person.waits(for: "That was the last step.")
            person.says("go back")
            try await person.waits(for: "Step 5 of 5. Serve.")
            person.says("go to step 9")
            try await person.waits(for: "There are only 5 steps.")
            #expect(try await place(kitchen) == 4)
        }
    }

    @Test func keepsThePlaceWhenTheAppCloses() async throws {
        try await cooking(kitchen()) { person, _ in
            person.says("next")
            person.says("next")
            try await person.waits(for: "Step 3 of 5.")
        }
        let again = kitchen()
        try await cooking(again) { person, _ in
            try await person.waits(for: "Step 3 of 5. Fry each pancake")
            #expect(person.spoken.first == "Step 3 of 5.")
            person.says("next")
            try await person.waits(for: "Step 4 of 5.")
        }
    }

    @Test func pausesAndGoesOn() async throws {
        let kitchen = kitchen()
        try await cooking(kitchen, wordSeconds: 0.05) { person, _ in
            try await person.waits(for: "Whisk the flour")
            person.says("stop")
            try await Task.sleep(for: .milliseconds(400))
            let count = person.spoken.count
            try await Task.sleep(for: .milliseconds(200))
            #expect(person.spoken.count == count)
            person.says("continue")
            try await person.waits(for: "rest for 10 minutes.")
            #expect(try await place(kitchen) == 0)
        }
    }

    @Test func aTimerIsSetAndAnnounced() async throws {
        let kitchen = kitchen()
        // The step that is being read has the same words, and the microphone hears them too.
        try await cooking(kitchen, echoes: true) { person, _ in
            try await person.waits(for: "for 10")
            person.says("Timer for 10 minutes")
            try await person.waits(for: "I'll call you in 10 minutes.")
            person.says("set a pasta timer for 8 minutes")
            try await person.waits(for: "I'll call you in 8 minutes, for pasta.")
            #expect(await bell.rings.map(\.seconds) == [600, 480])
            person.says("how much time is left")
            try await person.waits(for: "to go. The 10 minute timer has")
            clock.advance(481)
            try await person.waits(for: "Time's up. Your pasta timer is over.")
            clock.advance(120)
            try await person.waits(for: "Time's up. Your 10 minute timer is over.")
            try await Task.sleep(for: .milliseconds(200))
            #expect(person.spoken.count { $0.contains("10 minute timer is over") } == 1)
            #expect(try await kitchen.book().timers.isEmpty)
        }
    }

    @Test func aTimerOutlivesTheApp() async throws {
        try await cooking(kitchen()) { person, _ in
            person.says("set a timer")
            try await person.waits(for: "The recipe's time is 10 minutes. I'll call you in 10 minutes.")
        }
        clock.advance(900)
        try await cooking(kitchen()) { person, _ in try await person.waits(for: "Your 10 minute timer was over 5 minutes ago.") }
    }

    @Test func aTimerIsCancelled() async throws {
        let kitchen = kitchen()
        try await cooking(kitchen) { person, _ in
            person.says("next")
            person.says("set a timer")
            try await person.waits(for: "For how long?")
            person.says("timer for five minutes")
            try await person.waits(for: "I'll call you in 5 minutes.")
            person.says("timer for six minutes")
            try await person.waits(for: "I'll call you in 6 minutes.")
            person.says("cancel the timer")
            try await person.waits(for: "Which one?")
            person.says("cancel the five minute timer")
            try await person.waits(for: "The 5 minute timer is off.")
            #expect(try await kitchen.book().timers.map(\.seconds) == [360])
            #expect(await bell.cancelled.map(\.seconds) == [300])
        }
    }

    @Test func amountsAreTheRecipesOwn() async throws {
        // The model can only point at lines.
        let model = Scripted(reach: .nowhere) { request in .answer(Picked(numbers: request.about!.text.contains("dairy") ? [3, 99] : [])) }
        try await cooking(kitchen(), model) { person, _ in
            person.says("how much flour do I need")
            try await person.waits(for: "250 g flour.")
            person.says("is any dairy used here")
            try await person.waits(for: "1 1/2 cups milk.")
            person.says("how much sugar")
            try await person.waits(for: notFoundText)
            person.says("what are the ingredients")
            try await person.waits(for: "Here is the list. 250 g flour. 2 eggs. 1 1/2 cups milk.")
        }
    }

    @Test func aSlowModelDoesntHoldUpNext() async throws {
        let model = Scripted(reach: .nowhere) { _ in
            try? await Task.sleep(for: .seconds(30))
            return .answer(Picked(numbers: []))
        }
        let kitchen = kitchen()
        try await cooking(kitchen, model) { person, _ in
            try await person.waits(for: "10 minutes.")
            person.says("is any dairy used here")
            try await person.waits(for: "Let me look.")
            let start = Date()
            person.says("next")
            try await person.waits(for: "Step 2 of 5.")
            #expect(Date().timeIntervalSince(start) < 2)
            // Also when the command comes right after the question.
            person.says("is any dairy used here")
            person.says("next")
            try await person.waits(for: "Step 3 of 5.")
            #expect(Date().timeIntervalSince(start) < 4)
        }
    }

    @Test func aChangeIsMadeOnce() async throws {
        let kitchen = kitchen()
        try await kitchen.save(#require(Recipe(pasted: pancakes, id: "p")))
        try await kitchen.open("p")
        _ = try await kitchen.walk(Order(.walk, 1), key: "a")
        _ = try await kitchen.walk(Order(.walk, 1), key: "a")
        #expect(try await place(kitchen) == 1)
        _ = try await kitchen.add(Order(.timer, 60), key: "t")
        _ = try await kitchen.add(Order(.timer, 60), key: "t")
        #expect(try await kitchen.book().timers.count == 1)
    }
}
