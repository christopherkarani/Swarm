import Foundation
@testable import Swarm
import SwarmTesting
import Testing

private let helper = #Agent("helper", "Talks.") { (message: Message) in try await reply("Be kind.", to: message) }

private let readPage = Tool<Int, String>("read_page", "Reads a page.", does: .reads, sends: .nowhere)
private let post = Tool<String, String>("post", "Posts it.", does: .changes, sends: .nowhere)
private let reader = #Agent("reader") { (goal: String) in try await pursue(goal, with: [readPage, post], atMost: 12, as: String.self) }


private let findNames = #Agent("names") { (book: String) in try await ask("List every name.", about: book, as: [String].self, long: .inPieces) }
private let sumUp = #Agent("sum_up") { (book: String) in try await ask("Who did it?", about: book, long: .inPieces) }
private let noPieces = #Agent("no_pieces") { (book: String) in try await ask("Who did it?", about: book) }

/// Keeps every line that has a number in it, and answers with everything it can see about what was asked.
private func memory(_ holds: Int) -> Scripted {
    Scripted(holds: holds) { request in
        if request.wants == .list(.text) {
            let facts = (request.about?.text ?? "").split(separator: "\n").filter { $0.hasPrefix("Person: ") && $0.contains("number") }
            return .value(.list(facts.map { .string(String($0.dropFirst(8).prefix(40))) }))
        }
        let asked = request.about?["text"]?.text ?? ""
        guard let topic = asked.split(separator: "?").first?.split(separator: " ").last, asked.hasPrefix("What") else { return .answer("Noted.") }
        let seen = (request.conversation?.recap ?? []) + (request.conversation?.past.map(\.text) ?? [])
        return .value(.string(seen.last { $0.contains("number of \(topic) ") } ?? "I don't know"))
    }
}

@Suite struct FitTests {
    @Test(arguments: [4096, 8192]) func aLongChatStaysShortEnoughAndIsRemembered(holds: Int) async throws {
        let model = memory(holds), world = World("phone", models: [.standard: model])
        let talk = Talk(with: helper, in: world, id: "a")
        for index in 1...100 {
            let isFact = index <= 20
            try await talk.says(isFact ? "The number of thing\(index) is \(index * 7)" : "Chat \(index): " + String(repeating: "the weather is lovely today. ", count: 8))
            if index % 7 == 0 { try await world.recap("a") }
        }
        #expect(try await talk.chat.lines().count > 200)
        for index in 1...20 {
            #expect(try await talk.says("What is the number of thing\(index)?")?.hasPrefix("The number of thing\(index) is \(index * 7)") == true)
        }
        for request in await model.requests { #expect(Fit.tokens(request) <= holds - Fit.room(holds)) }
    }

    @Test func recapsByItselfWhenNobodyDidBefore() async throws {
        let model = memory(3000), world = World("phone", models: [.standard: model])
        let past = (1...120).map { Turn.Past(said: Said(.person, $0 == 3 ? "The number of keys is 41" : "Something long and dull that nobody needs to hear again, part \($0)"), limit: .anywhere) }
        let run = SavedRun(id: "r", person: "me", agent: helper.blueprint, input: try Value(encoding: Message("What is the number of keys?")), startedAt: Date(),
                           chat: Turn(chat: "a", number: 1, covers: 120, past: past))
        try await world.store.create(run)
        _ = try await world.chats.open(ChatState(id: "a", person: "me", agent: "helper"))
        let done = try await world.drive("r")
        #expect(done.status == .done)
        #expect(done.events.contains { if case .tooLong = $0.fact { true } else { false } })
        #expect(Run<String>(done).output == "The number of keys is 41")
        // The same again, without a model.
        #expect(world.replay(done, with: helper).isSame)
    }

    @Test func privateLinesAreRecappedApart() async throws {
        // A cloud model may not write the recap of what has to stay on the phone.
        let world = World("phone", models: [.standard: memory(2000)])
        _ = try await world.chats.open(ChatState(id: "a", person: "me", agent: "helper"))
        for index in 1...60 {
            _ = try await world.chats.add(ChatLine(id: "\(index)", at: Date(), limit: index % 2 == 0 ? .nowhere : .anywhere, .person(Message("The number of x\(index) is a long text about nothing at all"))), to: "a")
        }
        _ = try await world.chats.add(ChatLine(id: "began 1", at: Date(), limit: .anywhere, .began(turn: 1, covers: 60, run: "r")), to: "a")
        try await world.recap("a")
        let recaps = try #require(try await world.chats.chat("a")?.recaps)
        #expect(recaps.map(\.limit) == [.anywhere])
        #expect(!recaps[0].facts.contains { $0.contains("x2 ") })
    }

    @Test func factsArePutTogetherByCode() {
        let known = ["The person's train pass runs out on 30 March.", "The person's dog is called Rex."]
        let long = (1...6).map { "The person's friend number \($0) lives in town\($0)" }.joined(separator: ". ")
        let facts = Recap.joined(known, ["The person's gym pass runs out on 30 March.", "The person's age is not specified.", "The person has a question about every fact about the person and the people and things in their life", "The person's dog is called Rex", long])
        #expect(facts.count == 9)
        #expect(facts.contains("The person's friend number 6 lives in town6."))
        #expect(facts.filter { $0.contains("Rex") }.count == 1)
    }

    @Test func cutsOldResultsAndCanOpenThem() async throws {
        let log = ToolLog(), page = String(repeating: "words on a page ", count: 180)
        let model = Scripted(holds: 4000) { request -> Scripted.Reply in
            switch request.turns.count {
            case 0: .call(post, "first")
            case 1...5: .call(readPage, request.turns.count)
            case 6: .use([("open_result", "2.1")])
            default: .value(.string(request.turns.last!.results[0].text))
            }
        }
        let world = World("phone", models: [.standard: model]).faking(readPage, log) { "Page \($0): \(page)" }.faking(post, log) { _ in String(repeating: "posted ", count: 60) }.allowing(post)
        #expect(try await world.start(reader, "Read it").finished() == "\"Page 1: \(page)\"")
        let last = try #require(await model.requests.last)
        #expect(last.turns[2].results[0].text.contains("shortened. Number 3.1"))
        #expect(last.turns[0].results[0].text.count > 300)
        #expect(last.tools.map(\.name) == ["read_page", "post", "open_result"])
    }

    @Test func readsLongMaterialInPieces() async throws {
        let book = (1...400).map { $0 % 50 == 0 ? "Then Name\($0) came in." : "It rained on the town, and nobody spoke of it." }.joined(separator: "\n")
        let model = Scripted(holds: 2500) { request in
            let found = (request.about?.text ?? "").split { !$0.isLetter && !$0.isNumber }.filter { $0.hasPrefix("Name") }.map(String.init)
            return request.wants == .text ? .value(.string(found.joined(separator: " "))) : .value(.list(found.map(Value.string)))
        }
        let world = World("phone", models: [.standard: model]), all = (1...8).map { "Name\($0 * 50)" }
        #expect(try await world.start(findNames, book).finished() == all)
        #expect(try await world.start(sumUp, book).finished() == all.joined(separator: " "))
        let failure = await #expect(throws: Failure.self) { try await world.start(noPieces, book).finished() }
        #expect(failure?.problem.contains("too long") == true)
        #expect(failure?.fix.contains(".inPieces") == true)
    }

    @Test func longLinesAreCutAtSentences() {
        let pieces = Fit.pieces(String(repeating: "It was a dark night. ", count: 60), of: 50)
        #expect(pieces.count > 3 && pieces.allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("night.") }, "\(pieces)")
    }

    @Test func aModelCanSayItIsTooLong() async throws {
        let model = Refusing()
        let world = World("phone", models: [.standard: model])
        #expect(try await world.start(sumUp, String(repeating: "It was a dark night. ", count: 300)).finished() == "ok")
    }

    @Test func checkWarnsAboutASmallModel() async throws {
        let wordy = Tool<String, String>("wordy", String(repeating: "This tool is explained at great length. ", count: 250), does: .reads, sends: .nowhere)
        let agent = #Agent("wordy_agent") { (goal: String) in try await pursue(goal, with: [wordy], atMost: 5, as: String.self) }
        let problems = World("phone", models: [.standard: Scripted([], holds: 4096)]).faking(wordy, ToolLog(), returning: "").check(agent)
        #expect(problems.contains { $0.problem.contains("takes 4096 in all") })
        #expect(World("cloud", models: [.standard: Scripted([])]).faking(wordy, ToolLog(), returning: "").check(agent).isEmpty)
    }
}

/// Has no limit it knows of, and refuses what is long.
private struct Refusing: Model {
    let name = "refusing"
    let reach = Reach.internet
    func reply(to request: ModelRequest) async throws -> ModelReply {
        let size = Fit.tokens(request)
        if size > 1200 { throw ModelError.tooLong(by: size - 1200) }
        return ModelReply(.answer("ok"), model: name)
    }
}

extension Run {
    fileprivate func finished() throws -> Output {
        if let failure { throw failure }
        return try #require(output)
    }
}
