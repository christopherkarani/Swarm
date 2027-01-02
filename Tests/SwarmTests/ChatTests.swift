import Foundation
@testable import Swarm
@testable import SwarmCommands
import SwarmTesting
import Testing

@Generable struct Refund { var order: String; var cents: Int }

private let findOrder = Tool<String, String>("find_order", "Looks an order up.", does: .reads, sends: .nowhere)
private let refund = Tool<Refund, Nothing>("refund", "Pays an order back.", does: .changes, sends: .nowhere)
private let notify = Tool<String, Nothing>("notify", "Sends a message.", does: .changes, sends: .internet, afterCrash: .sendAgain)

private let shopHelper = #Agent("shop_helper", "Answers a shop's customers.") { (message: Message) in
    return try await reply("Help this customer.", to: message, with: [findOrder, refund], atMost: 6)
}

/// Asks for a refund when it hears the word, and otherwise says what it was told and how much it knows.
private let shopModel = Scripted { request in
    let text = request.about?["text"]?.text ?? ""
    if text.contains("refund"), request.turns.isEmpty { return .call(refund, Refund(order: "1182", cents: 2000)) }
    if text.contains("refund") { return .answer(request.turns[0].results[0].isError ? "The owner said no" : "Paid back") }
    return .answer("\(text) (\(request.conversation?.past.count ?? -1) before)")
}

private func shop(_ log: ToolLog, _ model: any Model = shopModel, _ store: any RunStore = MemoryStore()) -> World {
    World("shop", models: [.standard: model], store: store).faking(findOrder, log, returning: "sent").faking(refund, log).asking(refund, of: "owner-7")
}

private func stores() throws -> [any RunStore] {
    [MemoryStore(), try FileStore(FileManager.default.temporaryDirectory.appendingPathComponent("swarm-chats-\(UUID().uuidString)"))]
}

@Suite struct ChatTests {
    private let log = ToolLog()

    @Test func remembersWhatWasSaid() async throws {
        for store in try stores() {
            let talk = Talk(with: shopHelper, in: shop(log, shopModel, store), id: "telegram:1001/a")
            #expect(try await talk.says("Hello") == "Hello (0 before)")
            #expect(try await talk.says("Again") == "Again (2 before)")
            // The same chat in another process.
            let later = shop(log, shopModel, store).chat("telegram:1001/a", with: shopHelper, for: "customer")
            var last: Chat.Update?
            for try await update in later.send("Third") { last = update }
            #expect(last == .done("Third (4 before)"))
        }
    }

    @Test func whatCannotBeRightIsNeverAskedAbout() async throws {
        let limit = Locked(1000), careful = shop(log).requiring(refund) { refund, context in
            #expect(context.person == "customer")
            guard refund.cents <= limit.with({ $0 }) else { throw Failure(problem: "Too much") }
        }
        let talk = Talk(with: shopHelper, in: careful)
        #expect(try await talk.says("I want a refund") == "The owner said no")
        #expect(try await careful.questions(for: "owner-7").isEmpty)
        #expect(await shopModel.requests.last { $0.turns.count == 1 } != nil)
        // It is looked at again after the yes.
        limit.with { $0 = 5000 }
        let other = Talk(with: shopHelper, in: careful, id: "b")
        try await other.says("I want a refund")
        #expect(other.waitingFor(refund)?.cents == 2000)
        limit.with { $0 = 1000 }
        #expect(try await other.answers(.yes) == "The owner said no")
        #expect(await log.uses.isEmpty)
    }

    /// Deleting a chat starts its numbers again, and a payment service must not take the next refund for the last one.
    @Test func aDeletedChatNeverRepeatsAKey() async throws {
        let keys = Locked<[String]>([]), clock = TestClock()
        let world = World("shop", models: [.standard: shopModel]).faking(findOrder, log, returning: "sent").using(clock).allowing(refund)
            .providing(refund) { _, context in keys.with { $0.append(context.key) }; return Nothing() }
        for _ in 0 ..< 2 {
            try await Talk(with: shopHelper, in: world, id: "one").says("I want a refund")
            try await world.forget("customer")
            clock.advance(minutes: 1)
        }
        #expect(Set(keys.with { $0 }).count == 2)
    }

    @Test func asksTheOwnerAndKeepsTalking() async throws {
        let world = shop(log), talk = Talk(with: shopHelper, in: world)
        try await talk.says("I want a refund")
        #expect(talk.waitingFor(refund)?.cents == 2000)
        #expect(talk.asked == "owner-7")
        let question = try #require(talk.question)
        #expect(try await world.questions(for: "customer").isEmpty)
        #expect(try await world.questions(for: "owner-7") == [question])
        #expect(try await world.answer(question.id, .yes, by: "customer") == .notAllowed)
        // The customer goes on, and the model knows what is still open.
        #expect(try await talk.says("Are you there?") == "Are you there? (2 before)")
        #expect(await shopModel.requests.last { $0.about?["text"] == "Are you there?" }?.conversation?.past.last?.text.contains("Still waiting") == true)
        #expect(await log.uses.isEmpty)
        var last: Chat.Update?
        for try await update in talk.chat.answer(question, .yes, by: "owner-7") { last = update }
        #expect(last == .done("Paid back"))
        #expect(await log.inputs(of: refund) == [Refund(order: "1182", cents: 2000)])
        #expect(try await talk.says("Thanks") == "Thanks (4 before)")
    }

    @Test func oneMessageTwiceIsAnsweredOnce() async throws {
        let model = Scripted([.answer("one")]), chat = shop(log, model).chat("a", with: shopHelper)
        var updates: [Chat.Update] = []
        for _ in 0 ..< 2 { for try await update in chat.send("Hi", id: "m1") { updates.append(update) } }
        #expect(updates.filter { $0 == .done("one") }.count == 1)
        #expect(await model.requests.count == 1)
    }

    @Test(.timeLimit(.minutes(1))) func messagesThatArriveTogetherAreOneTurn() async throws {
        let model = Scripted { request in
            try await Task.sleep(for: .milliseconds(100))
            return .answer(request.about?["text"]?.text ?? "")
        }
        for store in try stores() {
            let chat = shop(log, model, store).chat("a", with: shopHelper)
            let first = Task { try await chat.send("one").reduce(into: [Chat.Update]()) { $0.append($1) } }
            while try await chat.lines().count < 2 { try await Task.sleep(for: .milliseconds(5)) }
            let second = chat.send("two"), third = chat.send("three")
            var last: Chat.Update?
            for try await update in third { last = update }
            #expect(last == .done("two\nthree"))
            for try await update in second { last = update }
            #expect(last == .done("two\nthree"))
            #expect(try await first.value.last == .done("one"))
        }
    }

    @Test func aTurnCutOffAnywhereIsFinishedOnce() async throws {
        // Every prefix of the lines and events that one turn saves is a place where a process can die.
        for store in try stores() {
            let world = shop(log, shopModel, store)
            _ = try await world.receive("Hello", in: "a", of: shopHelper, from: "customer")
            // Died after creating the run and before saying so in the chat.
            let began = try await world.advance("a", shopHelper)
            #expect(try await world.advance("a", shopHelper)?.id == began?.id)
            // Died after the answer was in the chat and before the run was done.
            let run = try #require(try await store.load(began!.id))
            try await world.tell(run, .agent("Hello (0 before)", run: run.id), .anywhere)
            _ = try await world.drive(run.id)
            let answers = try await world.chats.lines(of: "a", after: 0, limit: 100).filter { if case .agent = $0.fact { true } else { false } }
            #expect(answers.count == 1)
            #expect(try await world.advance("a", shopHelper) == nil)
        }
    }

    @Test func showsTheTextWhileItIsWritten() async throws {
        let chat = shop(log, Typing()).chat("a", with: shopHelper)
        var updates: [Chat.Update] = []
        for try await update in chat.send("Hi") { updates.append(update) }
        #expect(updates == [.text(""), .text("He"), .text("Hello"), .done("Hello")])
    }

    private struct Typing: Model {
        let reach = Reach.nowhere
        func reply(to request: ModelRequest) async throws -> ModelReply { ModelReply(.answer("Hello"), model: "typing") }
        func reply(to request: ModelRequest, writing: @escaping @Sendable (String) -> Void) async throws -> ModelReply {
            writing("He")
            writing("Hello")
            return try await reply(to: request)
        }
    }

    @Test func privateLinesStayAwayFromCloudModels() async throws {
        let health = Tool<Nothing, String>("health", "Health notes.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
        let store = MemoryStore()
        let asks = #Agent("notes") { (message: Message) in try await reply("Help.", to: message, with: [health]) }
        let phone = World("phone", models: [.standard: Scripted([.call(health, Nothing()), .answer("You have asthma")], reach: .nowhere)], mayReach: .internet, store: store).faking(health, log, returning: "asthma")
        #expect(try await Talk(with: asks, in: phone, id: "a").says("What do I have?") == "You have asthma")
        let cloud = Scripted([.answer("Hello")])
        let plain = #Agent("notes") { (message: Message) in try await reply("Help.", to: message) }
        try await Talk(with: plain, in: World("cloud", models: [.standard: cloud], store: store), id: "a").says("Hi")
        let past = try #require(await cloud.requests.first?.conversation?.past)
        #expect(past.map(\.who) == [.person, .note])
        #expect(!past.contains { $0.text.contains("asthma") })
    }

    @Test func limitsMessagesAndCost() async throws {
        let clock = TestClock(), store = MemoryStore()
        let talk = Talk(with: shopHelper, in: shop(log, shopModel, store).limiting(messagesPerDay: 2).using(clock))
        try await talk.says("1")
        try await talk.says("2")
        await #expect(throws: ChatLimit.messagesToday(2)) { try await talk.says("3") }
        clock.advance(days: 1)
        #expect(try await talk.says("4") != nil)

        let problems = shop(log, Scripted([], dollarsPerReply: nil), MemoryStore()).limiting(dollarsPerMonth: 1).check(shopHelper)
        #expect(problems.map(\.problem) == ["The price of the .standard model isn't known, so its cost can't be limited"])
        let costly = Costly(), world = shop(log, costly, MemoryStore()).limiting(dollarsPerMonth: 5).using(clock)
        let chat = Talk(with: shopHelper, in: world)
        try await chat.says("1")
        try await chat.says("2")
        await #expect(throws: ChatLimit.budgetThisMonth) { try await chat.says("3") }
        let run = try await world.start(shopHelper, Message("Outside a chat"))
        #expect(run.status == .stopped)
        #expect(run.saved.wakeAt! > clock.now)
        clock.advance(days: 31)
        #expect(try await world.resume(run).output == "Hi")
    }

    private struct Costly: Model {
        let reach = Reach.internet
        var price: Price? { Price(input: 1, output: 3) }
        func reply(to request: ModelRequest) async throws -> ModelReply { ModelReply(.answer("Hi"), model: "costly", inputTokens: 0, outputTokens: 1_000_000) }
    }

    @Test func waitsForATime() async throws {
        let followUp = #Agent("follow_up") { (message: Message) in
            try await wait(days: 3)
            return try await reply("Ask how it went.", to: message)
        }
        let clock = TestClock(), world = shop(log, Scripted([.answer("How did it go?")])).using(clock)
        let talk = Talk(with: followUp, in: world)
        #expect(try await talk.says("Exam today") == nil)
        #expect(talk.paused?.hasPrefix("Waiting until 2027-01-18") == true)
        clock.advance(days: 2)
        #expect(try await talk.goesOn() == nil)
        clock.advance(days: 1)
        #expect(try await talk.goesOn() == "How did it go?")

        let until = #Agent("until") { (date: Date) in
            try await wait(until: date)
            return "woke"
        }
        let run = try await world.start(until, clock.now.addingTimeInterval(60))
        #expect(run.status == .stopped && run.saved.wakeAt == clock.now.addingTimeInterval(60))
        clock.advance(minutes: 1)
        #expect(try await world.resume(run).output == "woke")
    }

    @Test func aHarmlessChangeIsMadeAgain() async throws {
        let agent = #Agent("tell") { (text: String) in try await notify(text) }
        let tries = Locked(0)
        let world = World("test", models: [:], mayReach: .internet).allowing(notify).providing(notify) { _ in
            let count = tries.with { $0 += 1; return $0 }
            if count < 3 { throw OutcomeUnknown() }
            return Nothing()
        }
        #expect(try await world.start(agent, "Hi").status == .done)
        #expect(tries.with { $0 } == 3)
        let lost = world.providing(notify) { _ in tries.with { $0 += 1 }; throw OutcomeUnknown() }
        #expect(try await lost.start(agent, "Hi").failure?.problem == "notify was tried 4 times, and never said how it ended")
        #expect(tries.with { $0 } == 7)
    }

    @Test func oneQuestionGoesToOnePerson() async throws {
        let both = #Agent("both") { (text: String) in
            try await refund(Refund(order: text, cents: 1))
            try await notify(text)
        }
        let world = shop(log).faking(notify, log)
        var run = try await world.start(both, "a", for: "ada")
        #expect(run.question?.person == "owner-7" && run.question?.changes.count == 1 && run.question?.isComplete == false)
        run = try await world.approve(run, by: "owner-7")
        #expect(run.question?.person == "ada")
        #expect(try await world.approve(run, by: "ada").status == .done)
    }

    @Test func aFailedAnswerDoesntEndTheChat() async throws {
        let talk = Talk(with: shopHelper, in: shop(log, Scripted([.fail(.refused("no")), .answer("Better")])))
        await #expect(throws: Failure.self) { try await talk.says("Hi") }
        #expect(try await talk.says("Hi again") == "Better")
    }

    @Test func anAnswerCanBeReplayed() async throws {
        let world = shop(log), talk = Talk(with: shopHelper, in: world)
        try await talk.says("Hello")
        try await talk.says("Again")
        let id = try #require(try await talk.chat.lines().last?.run), run = try #require(try await world.store.load(id))
        #expect(world.replay(run, with: shopHelper).isSame)
        #expect(run.events.contains { $0.madeFrom.contains(0) })
    }

    @Test func talksInTheTerminal() async throws {
        let commands = Commands(shop(log), agents: [shopHelper, schoolLetter])
        let (first, worked) = await commands.perform(["chat", "shop_helper", "Hello", "--chat", "t"])
        #expect(worked && first["reply"] == "Hello (0 before)")
        let (asked, _) = await commands.perform(["chat", "shop_helper", "a refund please", "--chat", "t"])
        #expect(asked["question"]?["person"] == "owner-7")
        let (answered, _) = await commands.perform(["answer", asked["question"]?["id"]?.text ?? "", "yes", "--person", "owner-7"])
        #expect(answered["output"] == "Paid back")
        guard case .list(let lines) = await commands.perform(["chats", "t"]).0 else { Issue.record("no lines"); return }
        #expect(lines.last?["agent"] == "Paid back")
        #expect(await commands.perform(["chat", "school_letter", "x"]).0["fix"] == "A chat agent takes a Message and returns a String")
    }
}

extension World {
    fileprivate func receive(_ text: String, in chat: String, of agent: Agent<Message, String>, from person: Person) async throws -> ChatLine? {
        try await receive(Message(text), in: chat, of: agent, from: person)
    }
}

private let pay = Tool<Int, Nothing>("pay", "Pays.", does: .changes, sends: .nowhere)
private let payer = #Agent("payer") { (cents: Int) in
    try await pay(cents)
    return cents
}

@Suite struct NewsTests {
    /// News that couldn't be told is told again, with the same id, and nothing is saved before that.
    @Test func tellsEverythingAtLeastOnce() async throws {
        let told = Locked<[String]>([]), log = ToolLog()
        let world = World("test", models: [:]).faking(pay, log).telling { news in
            let isFirst = told.with { $0.append(news.id); return $0.count == 1 }
            if isFirst { throw CancellationError() }
        }
        let id = try await world.create(payer, 5, for: "ada")
        await #expect(throws: CancellationError.self) { try await world.drive(id) }
        #expect(try await world.questions(for: "ada").isEmpty)
        let run = try await world.drive(id)
        let question = try #require(run.question)
        #expect(told.with { $0 } == [question.id, question.id])
        #expect(try await world.answer(question.id, .yes, by: "ada") == .accepted)
        #expect(try await world.drive(id).status == .done)
        #expect(told.with { $0.count } == 3)
    }

    @Test func tellsOnceThatARunIsStuck() async throws {
        let told = Locked<[News.Kind]>([])
        let agent = #Agent("asker") { (text: String) in return try await ask("Answer.", about: text) }
        let world = World("test", models: [.standard: Scripted { _ in .fail(.misconfigured("The key is wrong")) }]).telling { news in told.with { $0.append(news.kind) } }
        let run = try await world.start(agent, "Hi")
        #expect(run.status == .stopped)
        _ = try await world.resume(run)
        #expect(told.with { $0.count } == 1)
        guard case .paused(let why, let until)? = told.with({ $0.first }) else { Issue.record("Not told"); return }
        #expect(why.contains("The key is wrong") && until != nil)
    }

    /// Someone taps the link in an email before the mail service has confirmed it.
    @Test func anAnswerWaitsUntilTheQuestionIsSaved() async throws {
        let (asked, send) = AsyncStream.makeStream(of: String.self)
        let world = World("test", models: [:]).faking(pay, ToolLog()).telling { news in
            guard case .question(let question) = news.kind else { return }
            send.yield(question.id)
            try await Task.sleep(for: .seconds(1.5))
        }
        let id = try await world.create(payer, 5, for: "ada")
        async let run = world.drive(id)
        for await question in asked {
            #expect(try await world.answer(question, .yes, by: "ada") == .accepted)
            break
        }
        _ = try await run
    }

    /// A service that can't say yet whether it paid is asked again, and the run goes on.
    @Test func looksAChangeUpAgainWhenThatIsUnknown() async throws {
        let looks = Locked(0)
        let world = World("test", models: [:]).providing(pay, happened: { _, _ in
            if looks.with({ $0 += 1; return $0 }) == 1 { throw OutcomeUnknown() }
            return Nothing()
        }) { _, _ in throw OutcomeUnknown() }
        let asked = try await world.start(payer, 5), run = try await world.approve(asked)
        #expect(run.status == .stopped)
        #expect(try await world.resume(run).output == 5)
    }

    @Test func aReturnedNilIsAnOutput() async throws {
        let agent = #Agent("finder") { (text: String) in return try await ask("Find it.", about: text, as: String?.self) }
        let run = try await World("test", models: [.standard: Scripted([.value(.null)])]).start(agent, "Hi")
        #expect(run.status == .done)
        #expect(run.output == .some(.none))
    }

    @Test func aScriptedModelCanCostSomething() async throws {
        let agent = #Agent("plain") { (message: Message) in return try await reply("Answer.", to: message, atMost: 8) }
        let world = World("test", models: [.standard: Scripted(dollarsPerReply: 8) { _ in .answer("Hi") }]).limiting(dollarsPerMonth: 15)
        #expect(world.facts(agent).mostReplies == 1)
        let talk = Talk(with: agent, in: world)
        try await talk.says("1")
        try await talk.says("2")
        await #expect(throws: ChatLimit.budgetThisMonth) { try await talk.says("3") }
    }
}
