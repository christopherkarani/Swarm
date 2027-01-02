import Foundation
@testable import Swarm
import SwarmTesting
import Testing

private let addItem = Tool<String, Nothing>("add_item", "Adds to the shopping list.", does: .changes, sends: .nowhere)
private let pay = Tool<Int, Nothing>("pay", "Pays money.", does: .changes, sends: .nowhere)
private let helper = #Agent("helper") { (message: Message) in try await reply("Help.", to: message, with: [addItem, pay]) }
private let long = "One two three four. Five six seven eight. Nine ten eleven twelve. Thirteen fourteen fifteen sixteen."

@Suite struct VoiceTests {
    private let person = VoiceStandIn()
    private let log = ToolLog()

    private func world(_ model: @escaping @Sendable (ModelRequest) async throws -> Scripted.Reply) -> World {
        World("phone", models: [.standard: Scripted(model)]).faking(addItem, log).faking(pay, log)
    }

    private func talking(_ world: World, patience: Double = 5, _ body: (Chat) async throws -> Void) async throws {
        let chat = world.chat("v", with: helper)
        let voice = VoiceChat(chat, ears: person, mouth: person, yesBySpeech: [addItem], patience: patience)
        let running = Task { for try await _ in voice.start() {} }
        defer { running.cancel() }
        try await body(chat)
    }

    private func answers(_ request: ModelRequest) -> Scripted.Reply {
        let text = request.about?["text"]?.text ?? ""
        if !request.turns.isEmpty { return .answer(request.turns.last!.results[0].isError ? "Fine, I won't." : "It is done.") }
        if text.contains("milk") { return .call(addItem, "milk") }
        if text.contains("pay") { return .call(pay, 5) }
        if text.contains("long") { return .answer(long) }
        return .answer("You said \(text).")
    }

    @Test(.timeLimit(.minutes(1))) func answersWhatIsSaid() async throws {
        try await talking(world(answers)) { chat in
            person.says("hello there")
            try await person.waits(for: "You said hello there.")
            #expect(try await chat.lines().contains { if case .agent("You said hello there.", _) = $0.fact { true } else { false } })
        }
    }

    @Test(.timeLimit(.minutes(1))) func keepsOnlyWhatWasHeard() async throws {
        let seen = Locked<[String]>([])
        try await talking(world { request in
            seen.with { $0 = request.conversation?.past.map(\.text) ?? [] }
            return answers(request)
        }) { chat in
            person.says("something long")
            try await person.waits(for: "Five six")
            person.says("wait a moment")
            try await person.waits(for: "You said wait a moment.")
            #expect(!person.spoken.joined(separator: " ").contains("Thirteen"))
            let before = seen.with { $0 }
            #expect(before.last?.hasPrefix("One two three four. Five six") == true && before.last?.contains("Thirteen") == false, "\(before)")
        }
    }

    @Test(.timeLimit(.minutes(1))) func doesNotAnswerItself() async throws {
        person.hearsItself()
        try await talking(world(answers)) { chat in
            person.says("something long")
            try await person.waits(for: "sixteen.")
            try await Task.sleep(for: .milliseconds(100))
            #expect(try await chat.lines().count { if case .person = $0.fact { true } else { false } } == 1)
            // Someone else still gets through.
            person.says("thanks a lot")
            try await person.waits(for: "You said thanks a lot.")
        }
    }

    /// The command is heard first, and then the sentence that it cut off.
    @Test(.timeLimit(.minutes(1))) func theSentenceThatACommandCutOffIsNotAMessage() async throws {
        person.hearsItself()
        try await talking(world(answers)) { chat in
            person.says("something long")
            try await person.waits(for: "three")
            person.says("stop")
            // The microphone is late.
            person.says("One two three four")
            try await person.waits(for: "You said stop.")
            try await Task.sleep(for: .milliseconds(300))
            let said = try await chat.lines().compactMap { if case .person(let message) = $0.fact { message.text } else { nil } }
            #expect(said == ["something long", "stop"])
        }
    }

    @Test(.timeLimit(.minutes(1))) func hearsACommandThatItIsSayingItself() async throws {
        try await talking(world { request in
            request.about?["text"]?.text == "start" ? .answer("Next, stir the soup for a while until it is thick and brown.") : answers(request)
        }) { _ in
            person.says("start")
            try await person.waits(for: "stir the")
            person.says("next")
            try await person.waits(for: "You said next.")
            #expect(!person.spoken.joined(separator: " ").contains("brown"))
        }
    }

    @Test(.timeLimit(.minutes(1))) func hearsARequestWithWordsItIsSaying() async throws {
        try await talking(world { request in
            request.about?["text"]?.text == "start" ? .answer("Add a little salt and let it simmer for 7 minutes, and then stir it well before you go on.") : answers(request)
        }) { _ in
            person.says("start")
            try await person.waits(for: "7 minutes")
            person.says("Set a timer for 7 minutes")
            try await person.waits(for: "You said Set a timer for 7 minutes.")
        }
    }

    @Test(.timeLimit(.minutes(1))) func aButtonCanSpeakForThePerson() async throws {
        let voice = VoiceChat(world(answers).chat("v", with: helper), ears: person, mouth: person)
        let running = Task { for try await _ in voice.start() {} }
        defer { running.cancel() }
        try await Task.sleep(for: .milliseconds(20))
        await voice.hear("hello")
        try await person.waits(for: "You said hello.")
    }

    @Test(.timeLimit(.minutes(1))) func speaksByItself() async throws {
        let voice = VoiceChat(world(answers).chat("v", with: helper), ears: person, mouth: person)
        let running = Task { for try await _ in voice.start() {} }
        defer { running.cancel() }
        person.says("something long")
        try await person.waits(for: "One two")
        #expect(try await voice.say("The pasta is ready.") == "The pasta is ready.")
        #expect(person.spoken.last == "The pasta is ready." && person.spoken.joined(separator: " ").contains("sixteen."))
        // Talked over, it stops.
        async let said = voice.say("Your second timer has ended and the bread should now come out.")
        try await person.waits(for: "second timer")
        person.says("thank you")
        #expect(try await said.contains("come out") == false)
        try await person.waits(for: "You said thank you.")
    }

    @Test(.timeLimit(.minutes(1))) func aSpokenYesIsOnlyForSafeChanges() async throws {
        try await talking(world(answers)) { _ in
            person.says("we need milk")
            try await person.waits(for: "Shall I do this?")
            person.says("Yes, please!")
            try await person.waits(for: "It is done.")
            #expect(await log.inputs(of: addItem) == ["milk"])
            person.says("pay the bill")
            try await person.waits(for: "I need a tap")
            person.says("yes")
            try await person.waits(for: "You said yes.")
            #expect(await log.inputs(of: pay).isEmpty)
        }
    }

    @Test(.timeLimit(.minutes(1))) func saysThatItIsChecking() async throws {
        try await talking(world { request in
            try await Task.sleep(for: .milliseconds(200))
            return answers(request)
        }, patience: 0.05) { _ in
            person.says("hello there")
            try await person.waits(for: "Let me check. You said hello there.")
        }
    }

    @Test func cutsSentences() {
        var cutter = Sentences()
        #expect(cutter.take("It costs 3.5") == [])
        #expect(cutter.take("It costs 3.50 dollars. And") == ["It costs 3.50 dollars."])
        #expect(cutter.take("It costs 3.50 dollars. And tax.", isAll: true) == ["And tax."])
        #expect(Sentences.spoken("- **Milk** from [the shop](https://e.com)") == "Milk from the shop")
    }
}
