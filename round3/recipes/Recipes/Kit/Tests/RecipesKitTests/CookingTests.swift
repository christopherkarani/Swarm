import Foundation
@testable import RecipesKit
import Swarm
import SwarmTesting
import Synchronization
import Testing

private final class Clock: Sendable {
    private let passed = Mutex(0.0)
    var now: Date { Date(timeIntervalSince1970: 1_800_000_000 + passed.withLock { $0 }) }
    func advance(_ seconds: Double) { passed.withLock { $0 += seconds } }
}

private actor FakeAlarms: Alarms {
    var ringing: [String] = []
    let isAllowed: Bool
    init(isAllowed: Bool = true) { self.isAllowed = isAllowed }
    func set(_ timer: KitchenTimer) -> Bool { ringing.append(timer.id); return isAllowed }
    func cancel(_ timer: KitchenTimer) { ringing.removeAll { $0 == timer.id } }
}

private let answers: @Sendable (ModelRequest) async throws -> Scripted.Reply = { request in
    request.about?["question"]?.text.contains("simmer") == true ? .answer(FoundLines(numbers: [6])) : .answer(FoundLines(numbers: []))
}

@Suite(.timeLimit(.minutes(1))) struct CookingTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let clock = Clock(), alarms = FakeAlarms(), person: VoiceStandIn
    private let kitchen: Kitchen

    init() async throws {
        person = VoiceStandIn()
        kitchen = Kitchen(folder: folder, now: { [clock] in clock.now })
        try await kitchen.open(kitchen.add(soup).id)
    }

    private func talking(_ model: @escaping @Sendable (ModelRequest) async throws -> Scripted.Reply = answers, _ body: (Headset, VoiceChat) async throws -> Void) async throws {
        let hurried = HurriedModel(Scripted(reach: .nowhere, model)), ears = Headset(ears: person, mouth: person, hurrying: hurried)
        let voice = VoiceChat(cookingWorld("test", kitchen, model: hurried, alarms: alarms).chat(UUID().uuidString, with: cook), ears: ears, mouth: ears)
        let running = Task { for try await _ in voice.start() {} }
        defer { running.cancel() }
        try await body(ears, voice)
    }

    private var step: Int { get async throws { try await kitchen.current().shown } }

    /// Waits until this was said so many times.
    private func said(_ text: String, times: Int) async throws {
        for _ in 0 ..< 1000 {
            if person.spoken.count(where: { $0.contains(text) }) >= times { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("“\(text)” wasn't said \(times) times: \(person.spoken)")
    }

    @Test func theAgentIsSound() {
        #expect(cookingWorld("test", kitchen, model: Scripted([], reach: .nowhere), alarms: alarms).check(cook).isEmpty)
        // Nothing may reach a cloud model.
        #expect(!cookingWorld("test", kitchen, model: Scripted([]), alarms: alarms).check(cook).isEmpty)
    }

    @Test func goesThroughTheRecipe() async throws {
        try await talking { ears, _ in
            ears.press(greeting)
            try await person.waits(for: "Tomato Soup. You can ask for the ingredients at any time. Step 1 of 4. Warm the oil and fry the garlic.")
            person.says("Next")
            try await person.waits(for: "simmer for 7 minutes.")
            person.says("Next")
            try await person.waits(for: "Blend until smooth.")
            person.says("Go back")
            try await said("simmer for 7 minutes.", times: 2)
            person.says("repeat")
            try await said("simmer for 7 minutes.", times: 3)
            person.says("repeat")
            try await said("simmer for 7 minutes.", times: 4)
            person.says("go to step 4")
            try await person.waits(for: "Season, Repeat, Set a timer for 5 minutes.")
            person.says("next")
            try await person.waits(for: "Enjoy your meal.")
            person.says("go back")
            try await said("Season, Repeat", times: 2)
            #expect(try await kitchen.timers().isEmpty)
        }
    }

    /// While it speaks, before it speaks, and the same word many times, with and without a pause.
    @Test(arguments: [0, 15, 60]) func everyCommandCounts(pause: Int) async throws {
        let steps = (1 ... 30).map { "\($0). Go back to the pan, then repeat with the next piece number \($0)." }.joined(separator: "\n")
        try await kitchen.open(kitchen.add("Long\nMethod\n" + steps).id)
        person.hearsItself()
        try await talking { ears, _ in
            ears.press(greeting)
            try await person.waits(for: "Step 1 of 30. Go back")
            for _ in 0 ..< 12 { person.says("next"); try await Task.sleep(for: .milliseconds(pause)) }
            try await person.waits(for: "Step 13 of 30. Go back to the pan, then repeat with")
            #expect(try await step == 13)
            for _ in 0 ..< 5 { person.says("go back"); try await Task.sleep(for: .milliseconds(pause)) }
            try await person.waits(for: "Step 8 of 30. Go back to the pan, then repeat with")
            #expect(try await step == 8)
            person.says("repeat")
            try await said("Step 8 of 30.", times: 2)
            try await said("the next piece number 8.", times: 1)
            #expect(try await step == 8)
        }
    }

    @Test func doesNotObeyItself() async throws {
        try await kitchen.open(kitchen.add("Odd\nMethod\n1. Next. Set a timer for 5 minutes. Repeat.\n2. Go back. Stop.\n3. Eat.").id)
        person.hearsItself()
        try await talking { ears, _ in
            ears.press(greeting)
            try await person.waits(for: "Repeat.")
            person.says("next")
            try await person.waits(for: "Stop.")
            try await Task.sleep(for: .milliseconds(200))
            #expect(try await step == 2)
            #expect(try await kitchen.timers().isEmpty)
        }
    }

    @Test func keepsThePlace() async throws {
        try await talking { ears, _ in
            ears.press(greeting)
            person.says("next")
            try await person.waits(for: "Step 2 of 4.")
        }
        // The app is closed and opened again.
        let again = Kitchen(folder: folder)
        #expect(try await again.current().shown == 2)
        #expect(try await again.move(understand(greeting)).news == .resumed)
        #expect(try await again.current().shown == 2)
        // After the end it begins again.
        _ = try await again.move(Wish(kind: .next, number: 9, label: nil))
        #expect(try await Kitchen(folder: folder).move(understand(greeting)).step == 1)
    }

    /// The step has the same words, so this could be taken for the phone's own voice.
    @Test func setsATimerWhileItSpeaksOfMinutes() async throws {
        person.hearsItself()
        try await talking { ears, voice in
            person.says("go to step 2")
            try await person.waits(for: "simmer for 7")
            person.says("set a timer for 7 minutes")
            try await person.waits(for: "Timer set for 7 minutes.")
            #expect(try await kitchen.timers().map(\.seconds) == [420])
            #expect(await alarms.ringing.count == 1)
            clock.advance(60)
            person.says("how long is left")
            try await person.waits(for: "6 minutes left on the 7 minute timer.")

            let bell = Task { await ringTimers(of: kitchen, every: 0.01) { (try? await voice.say($0)) ?? "" } }
            defer { bell.cancel() }
            try await Task.sleep(for: .milliseconds(50))
            #expect(!person.spoken.contains { $0.contains("Time's up") })
            clock.advance(361)
            try await person.waits(for: "Time's up! The 7 minute timer is done.")
            try await Task.sleep(for: .milliseconds(100))
            #expect(person.spoken.count { $0.contains("Time's up") } == 1)
            #expect(try await kitchen.timers().isEmpty)
        }
    }

    @Test func announcesATimerThatWasTalkedOver() async throws {
        _ = try await kitchen.setTimer(seconds: 10, label: "pasta")
        clock.advance(11)
        let tries = Mutex(0)
        let bell = Task { await ringTimers(of: kitchen, every: 0.01) { text in tries.withLock { $0 += 1; return $0 == 1 ? "Time's" : text } } }
        defer { bell.cancel() }
        for _ in 0 ..< 200 where try await !kitchen.timers().isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(tries.withLock { $0 } == 2)
    }

    @Test func announcesATimerThatEndedWhileClosed() async throws {
        _ = try await kitchen.setTimer(seconds: 420, label: nil)
        clock.advance(420 + 185)
        let again = Kitchen(folder: folder, now: { [clock] in clock.now })
        #expect(try await again.dueTimers().map(\.text) == ["Time's up! The 7 minute timer ended 3 minutes ago."])
    }

    @Test func cancelsTheRightTimer() async throws {
        let talk = Talk(with: cook, in: cookingWorld("test", kitchen, model: Scripted([], reach: .nowhere), alarms: alarms))
        #expect(try await talk.says("cancel the timer") == "No timer is running.")
        try await talk.says("set a pasta timer for 7 minutes")
        try await talk.says("set a timer for 10 minutes")
        #expect(try await talk.says("cancel the timer") == "I can cancel the pasta timer, or the 10 minute timer. Tell me which one.")
        #expect(try await talk.says("cancel the pasta timer") == "I cancelled the pasta timer.")
        #expect(try await talk.says("stop the timer") == "I cancelled the 10 minute timer.")
        #expect(await alarms.ringing.isEmpty)
        #expect(try await talk.says("set a timer") == "For how long? Tell me again, with the minutes.")
    }

    @Test func saysWhenTheAppHasToStayOpen() async throws {
        let talk = Talk(with: cook, in: cookingWorld("test", kitchen, model: Scripted([], reach: .nowhere), alarms: FakeAlarms(isAllowed: false)))
        #expect(try await talk.says("set a timer for 2 minutes") == "Timer set for 2 minutes. Keep the app open, because notifications are off.")
    }

    @Test func answersOnlyFromTheRecipe() async throws {
        try await talking(answers) { _, _ in
            person.says("How much garlic do I need?")
            try await person.waits(for: "2 cloves garlic.")
            person.says("How much saffron goes in?")
            try await person.waits(for: "The recipe doesn't mention saffron.")
            person.says("How long does it simmer?")
            try await person.waits(for: "The recipe says: Add the tomatoes and a cup of water and simmer for 7 minutes.")
            person.says("Can I freeze the leftovers?")
            try await person.waits(for: "The recipe doesn't say.")
            person.says("What do I need?")
            try await person.waits(for: "You need: 800 g tomatoes. 1.5 tbsp olive oil.")
        }
    }

    @Test func nobodyWaitsForTheModel() async throws {
        try await talking({ _ in try await Task.sleep(for: .seconds(50)); return .answer(FoundLines(numbers: [])) }) { _, _ in
            person.says("Can I freeze the leftovers?")
            try await Task.sleep(for: .milliseconds(100))
            person.says("next")
            try await person.waits(for: "Step 2 of 4.", seconds: 2)
            #expect(!person.spoken.contains { $0.contains("can't look") })
        }
    }

    @Test func worksWithoutAModel() async throws {
        let world = cookingWorld("test", kitchen, model: Scripted(reach: .nowhere) { _ in throw ModelError.unavailable("It is being downloaded", retryAfter: 300) }, alarms: alarms)
        let talk = Talk(with: cook, in: world)
        #expect(try await talk.says("Can I freeze it?") == "I can't look that up right now.")
        #expect(try await talk.says("next")?.hasPrefix("Step 2 of 4.") == true)
    }

    @Test func staysSilentWhenTold() async throws {
        try await talking { ears, _ in
            ears.press(greeting)
            try await person.waits(for: "Step 1 of 4.")
            person.says("stop")
            try await Task.sleep(for: .milliseconds(200))
            #expect(!person.spoken.joined(separator: " ").contains("garlic."))
            person.says("repeat")
            try await person.waits(for: "fry the garlic.")
            #expect(!person.spoken.contains { $0.contains("Sorry") })
        }
    }

    @Test func refusesTextWithoutSteps() async throws {
        await #expect(throws: Kitchen.Problem.self) { try await kitchen.add("Hello") }
    }

    @Test func doesNotReplaceAFileItCannotRead() async throws {
        let file = folder.appendingPathComponent("kitchen.json")
        try Data("damaged".utf8).write(to: file)
        await #expect(throws: (any Error).self) { try await Kitchen(folder: folder).add(soup) }
        #expect(try Data(contentsOf: file) == Data("damaged".utf8))
    }
}
