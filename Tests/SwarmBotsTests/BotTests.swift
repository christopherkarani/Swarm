import Foundation
@testable import Swarm
@testable import SwarmBots
import SwarmTesting
import Testing

@Generable struct Refund { var order: String; var cents: Int }
private let refund = Tool<Refund, Nothing>("refund", "Pays an order back.", does: .changes, sends: .nowhere)
private let helper = #Agent("shop_helper") { (message: Message) in try await reply("Help.", to: message, with: [refund]) }

private func model(slowly: Bool = false) -> Scripted {
    Scripted { request in
        let text = request.about?["text"]?.text ?? ""
        if text.contains("money back"), request.turns.isEmpty { return .call(refund, Refund(order: "1182", cents: 2000)) }
        if let result = request.turns.last?.results[0] { return .answer(result.isError ? "The shop said no" : "Your money is **on its way**") }
        if slowly { try await Task.sleep(for: .milliseconds(100)) }
        return .answer("You said \(text)")
    }
}

/// Writes one word every 50 ms, until it is cancelled.
private struct Talkative: Model {
    let reach = Reach.internet
    func reply(to request: ModelRequest) async throws -> ModelReply { try await reply(to: request) { _ in } }
    func reply(to request: ModelRequest, writing: @escaping @Sendable (String) -> Void) async throws -> ModelReply {
        var text = ""
        for index in 1 ... 400 {
            text += "word\(index) "
            writing(text)
            try await Task.sleep(for: .milliseconds(50))
        }
        return ModelReply(.answer(.string(text)), model: "talkative")
    }
}

@Suite struct BotTests {
    private let telegram = TelegramStandIn()
    private let log = ToolLog()

    private func world(_ store: any RunStore = MemoryStore(), _ model: any Model = model()) -> World {
        World("shop", models: [.standard: model], store: store).faking(refund, log)
    }

    /// Runs a bot while the body runs.
    private func with(_ world: World, listening: Listening? = nil, owner: Person? = "telegram:1001", _ body: () async throws -> Void) async throws {
        let bots = Bots(world, on: [Telegram(token: "1:test", waitSeconds: 1, transport: telegram.transport)], agent: helper, owner: owner, listening: listening, leaseSeconds: 1, checkingEvery: 0.02)
        let running = Task {
            do { try await bots.run() } catch is CancellationError {} catch { Issue.record("The bot ended: \(error)") }
        }
        defer { running.cancel() }
        try await body()
        running.cancel()
        _ = await running.result
    }

    @Test(.timeLimit(.minutes(1))) func answersAndAsksTheOwner() async throws {
        try await with(world()) {
            telegram.says("/start", from: 555)
            try await telegram.waits(for: "How can I help?", to: 555)
            telegram.says("Hello", from: 555)
            try await telegram.waits(for: "You said Hello", to: 555)
            telegram.says("I want my money back for 1182", from: 555)
            try await telegram.waits(for: "Ada wants this. OK?", to: 1001)
            try await telegram.waits(for: "I've asked about that", to: 555)
            #expect(telegram.messages(to: 1001).last?.text.contains("cents: 2000") == true)
            #expect(await log.uses.isEmpty)
            // A customer can't press the owner's button.
            #expect(!telegram.taps("Yes", as: 555))
            telegram.taps("Yes", as: 1001)
            try await telegram.waits(for: "Your money is <b>on its way</b>", to: 555)
            try await telegram.waits(for: "✔ Yes", to: 1001)
            #expect(await log.inputs(of: refund).count == 1)
        }
    }

    @Test(.timeLimit(.minutes(1))) func theOwnerHearsThatItFailedAfterAll() async throws {
        let broken = World("shop", models: [.standard: model()]).providing(refund) { _ in throw Failure(problem: "The bank is closed") }
        try await with(broken) {
            telegram.says("I want my money back", from: 555)
            try await telegram.waits(for: "Yes", to: 1001)
            telegram.taps("Yes", as: 1001)
            try await telegram.waits(for: "The bank is closed", to: 1001)
            try await telegram.waits(for: "The shop said no", to: 555)
        }
    }

    @Test(.timeLimit(.minutes(1))) func repeatsAndOutagesChangeNothing() async throws {
        try await with(world()) {
            telegram.fails(next: 3)
            for index in 1 ... 5 { telegram.says("message\(index)", from: 500 + index) }
            for index in 1 ... 5 { try await telegram.waits(for: "You said message\(index)", to: 500 + index, seconds: 20) }
            telegram.repeats(next: 5)
            telegram.says("last", from: 501)
            try await telegram.waits(for: "You said last", to: 501)
            for index in 1 ... 5 { #expect(telegram.messages(to: 500 + index).filter { $0.text == "You said message\(index)" }.count == 1) }
        }
    }

    @Test(.timeLimit(.minutes(1))) func theOwnerTakesAChatOver() async throws {
        let world = world()
        try await with(world) {
            telegram.says("Hello", from: 555)
            try await telegram.waits(for: "You said Hello", to: 555)
            telegram.says("/chats", from: 1001, name: "Owner")
            try await telegram.waits(for: "Ada", to: 1001)
            telegram.taps("Ada", as: 1001)
            try await telegram.waits(for: "🤖 You said Hello", to: 1001)
            telegram.says("Is a person there?", from: 555)
            try await telegram.waits(for: "👤 Ada: Is a person there?", to: 1001)
            telegram.says("Yes, it's me", from: 1001, name: "Owner")
            try await telegram.waits(for: "Yes, it's me", to: 555)
            telegram.says("/done", from: 1001, name: "Owner")
            try await telegram.waits(for: "I'm answering again", to: 1001)
            telegram.says("Bye", from: 555)
            try await telegram.waits(for: "You said Bye", to: 555)
            #expect(telegram.messages(to: 555).map(\.text) == ["You said Hello", "Yes, it's me", "You said Bye"])
        }
    }

    @Test(.timeLimit(.minutes(1))) func deletesEverythingAboutAPerson() async throws {
        let store = MemoryStore()
        try await with(world(store)) {
            telegram.says("My secret is blue", from: 555)
            try await telegram.waits(for: "You said My secret", to: 555)
            telegram.says("delete my data", from: 555)
            try await telegram.waits(for: "Delete it", to: 555)
            telegram.taps("Delete it", as: 555)
            try await telegram.waits(for: "Everything is deleted", to: 555)
            let left = await store.belongings(of: "telegram:555")
            #expect(left.runs.isEmpty && left.chats.isEmpty)
            telegram.says("Hi again", from: 555)
            try await telegram.waits(for: "You said Hi again", to: 555)
        }
    }

    @Test(.timeLimit(.minutes(1))) func stopsAnAnswerWhereThePersonSaysSo() async throws {
        let world = world(MemoryStore(), Talkative())
        try await with(world) {
            telegram.says("Talk", from: 555)
            while telegram.drafts(to: 555).count < 2 { try await Task.sleep(for: .milliseconds(10)) }
            telegram.stops(answer: 1, as: 555)
            try await telegram.waits(for: "word1", to: 555)
            let answer = try #require(telegram.messages(to: 555).first?.text)
            #expect(!answer.contains("word400"))
            // The chat holds the same words.
            #expect(try await world.chats.lines(of: "telegram:555", after: 0, limit: 10).contains { if case .agent(let text, _) = $0.fact { text.hasPrefix(answer.trimmingCharacters(in: .whitespaces)) } else { false } })
        }
    }

    @Test(.timeLimit(.minutes(1))) func readsVoiceNotesAndPictures() async throws {
        try await with(world(), listening: Listening { voice in String(decoding: voice.data, as: UTF8.self).uppercased() }) {
            telegram.sends(voice: Data("open today?".utf8), from: 555)
            try await telegram.waits(for: "You said OPEN TODAY?", to: 555)
            telegram.sends(photo: Data([1, 2]), saying: "what is this", from: 556)
            try await telegram.waits(for: "You said what is this", to: 556)
        }
        try await with(world()) {
            telegram.sends(voice: Data("hi".utf8), from: 557)
            try await telegram.waits(for: "can't listen to voice notes", to: 557)
        }
    }

    @Test(.timeLimit(.minutes(1))) func limitsAreOnFromTheStart() async throws {
        try await with(world().limiting(messagesPerDay: 2)) {
            for index in 1 ... 3 {
                telegram.says("m\(index)", from: 555)
                try await telegram.waits(for: index < 3 ? "You said m\(index)" : "write again tomorrow", to: 555)
            }
        }
    }

    @Test(.timeLimit(.minutes(1))) func anotherProcessTakesOver() async throws {
        let store = MemoryStore()
        try await with(world(store)) {
            telegram.says("one", from: 555)
            try await telegram.waits(for: "You said one", to: 555)
        }
        telegram.says("two", from: 555)
        try await with(world(store)) { try await telegram.waits(for: "You said two", to: 555) }
        #expect(telegram.messages(to: 555).map(\.text) == ["You said one", "You said two"])
    }

    @Test func writesHTML() {
        #expect(Markup.html("# Hi\n**a** < `b**c` [x](https://e.com/?a=1&b=2)") == #"<b>Hi</b>\#n<b>a</b> &lt; <code>b**c</code> <a href="https://e.com/?a=1&amp;b=2">x</a>"#)
        #expect(Markup.html("```swift\nlet a = 1\n```") == "<pre>let a = 1</pre>")
        let long = Telegram.parts(String(repeating: "A line of text\n", count: 600))
        #expect(long.count == 3 && long.allSatisfy { $0.count <= 3500 })
    }
}
