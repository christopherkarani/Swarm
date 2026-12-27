import Foundation
@testable import Swarm
import SwarmTesting
import Testing

@Generable enum Kind: String { case bill, letter, card }
@Generable struct Sorted { var kind: Kind; var amount: Double?; var tags: [String] }
@Generable struct Review { var isGood: Bool; var problem: String }

private let note = Tool<String, Nothing>("note", "Writes a note.", does: .changes, sends: .nowhere)
private let look = Tool<String, String>("look", "Looks something up.", does: .reads, sends: .nowhere)
private let book = Tool<String, String>("book", "Books a table and gives its number.", does: .changes, sends: .nowhere)
private let sam = "Sam"

private func shout(_ text: String) -> String { text.uppercased() }
private func total(_ prices: [Double], _ label: String) throws -> String {
    if prices.isEmpty { throw Failure(problem: "Nothing to add") }
    return "\(label): \(prices.reduce(0, +))"
}

private enum Shared {
    static let limit = 3
    static let look = Tool<String, String>("look", "Looks something up.", does: .reads, sends: .nowhere)
}

/// Runs an agent whose tools say what they were given, and returns the output and the notes.
private func result<Input, Output>(_ agent: Agent<Input, Output>, _ input: Input, _ model: Scripted = Scripted([]), sourceLocation: SourceLocation = #_sourceLocation) async throws -> (Output?, [String]) {
    let log = ToolLog()
    let world = World("test", models: [.small: model, .standard: model, .careful: model])
        .faking(note, log).faking(look, log) { "<\($0)>" }.faking(book, log) { "#\($0)" }
        .allowing(note, book)
    let run = try await world.start(agent, input)
    #expect(run.failure == nil, sourceLocation: sourceLocation)
    return await (run.output, log.inputs(of: note))
}

@Suite struct LanguageTests {
    @Test func switchesOverAnEnum() async throws {
        let agent = #Agent("sort") { (item: Sorted) in
            switch item.kind {
            case .bill:
                guard let amount = item.amount else { return "a bill without an amount" }
                if amount > 100, !item.tags.isEmpty { return "a large \(item.tags[0]) bill" }
                return "a bill for \(amount)"
            case .letter, .card:
                return item.kind == .card ? "a card" : "a letter"
            }
        }
        #expect(try await result(agent, Sorted(kind: .bill, amount: nil, tags: [])).0 == "a bill without an amount")
        #expect(try await result(agent, Sorted(kind: .bill, amount: 120.5, tags: ["gas"])).0 == "a large gas bill")
        #expect(try await result(agent, Sorted(kind: .bill, amount: 20.5, tags: ["gas"])).0 == "a bill for 20.5")
        #expect(try await result(agent, Sorted(kind: .letter, amount: nil, tags: [])).0 == "a letter")
        #expect(try await result(agent, Sorted(kind: .card, amount: nil, tags: [])).0 == "a card")
    }

    @Test func constantsRangesAndArithmetic() async throws {
        let agent = #Agent("count") { (start: Int) in
            let base = start * 2 + 1
            for number in 1 ... Shared.limit {
                try await note("\(sam) \(number + base)")
            }
            return base - Shared.limit
        }
        let (output, notes) = try await result(agent, 5)
        #expect(output == 8)
        #expect(notes == ["Sam 12", "Sam 13", "Sam 14"])
    }

    @Test func nestedCallsStringsAndOptionals() async throws {
        let agent = #Agent("nest") { (words: [String]) in
            _ = try await look("unused")
            try await note(look(look("a \"b\"\n")))
            try await note(try await Shared.look(words.first ?? "none"))
            try await note("""
            Two "lines"
            for \(words.count)
            """)
            async let last = look(words.last ?? "nobody")
            return try await last
        }
        let (output, notes) = try await result(agent, ["x", "y"])
        #expect(output == "<y>")
        #expect(notes == ["<<a \"b\"\n>>", "<x>", "Two \"lines\"\nfor 2"])
        #expect(try await result(agent, []).0 == "<nobody>")
    }

    @Test func ordinaryFunctionsAreSteps() async throws {
        let agent = #Agent("bill") { (prices: [Double]) in
            let text = try await attempt { return try total(prices, "Sum") } otherwise: { return nil }
            guard let text else { return "none" }
            try await note(shout(text))
            return text
        }
        #expect(try await result(agent, [1.5, 2]) == ("Sum: 3.5", ["SUM: 3.5"]))
        #expect(try await result(agent, []).0 == "none")
        let world = World("test", models: [:]).faking(note, ToolLog())
        #expect(world.check(agent).isEmpty)
        #expect(world.facts(agent).calculates == ["shout", "total"])
        // The run still knows where the text came from, and a changed agent uses the functions as they are now.
        let run = try await world.start(agent, [1.5, 2])
        #expect(run.question?.changes.first?.input == "SUM: 3.5")
        let changed = #Agent("bill") { (prices: [Double]) in
            let text = try total(prices, "Total")
            try await note(text)
            return text
        }
        let done = try await world.approve(run)
        #expect(try world.replay(#require(await world.store.load(done.id)), with: changed).changesNew.map(\.input) == ["Total: 3.5"])
    }

    @Test func aNoIsNotAFailureToWorkAround() async throws {
        let agent = #Agent("notes") { (text: String) in
            try await attempt { try await note(text) } otherwise: { try await note("Couldn't write \(text)") }
        }
        let log = ToolLog()
        let world = World("test", models: [:]).faking(note, log)
        let run = try await world.startAnswering(.no, agent, "a")
        #expect(run.status == .failed)
        #expect(run.failure?.problem.contains("said no") == true)
        #expect(await log.uses.isEmpty)
    }

    @Test func collectsAResultForEachItem() async throws {
        let agent = #Agent("digest") { (pages: [String]) in
            let notes = try await collect(pages, as: Review.self) { page in
                let sorted = try await ask("Sort.", about: page, as: Sorted.self)
                if sorted.kind == .bill { return nil }
                return Review(isGood: true, problem: try await look(sorted.tags[0]))
            }
            for one in notes { try await note(one.problem) }
            return notes.count
        }
        let model = Scripted { request in
            let page = request.about?.text ?? ""
            return .answer(Sorted(kind: page == "b" ? .bill : .card, amount: nil, tags: [page]))
        }
        let (output, notes) = try await result(agent, ["a", "b", "c"], model)
        #expect(output == 2)
        #expect(notes == ["<a>", "<c>"])
        #expect(try await result(agent, [], model).0 == 0)
        #expect(World("test", models: [.standard: model]).faking(note, ToolLog()).faking(look, ToolLog()) { $0 }.check(agent).isEmpty)
    }

    @Test func improvesUntilItIsGood() async throws {
        let agent = #Agent("write") { (topic: String) in
            let draft = try await ask("Write about this.", about: topic, by: .small)
            return try await improve(draft, atMost: 3) { draft in
                let review = try await ask("Is it clear?", about: draft, as: Review.self, by: .careful)
                if review.isGood { return nil }
                return try await ask("Fix this: \(review.problem)", about: draft)
            }
        }
        let model = Scripted([
            .answer("one"), .answer(Review(isGood: false, problem: "too short")), .answer("two"), .answer(Review(isGood: true, problem: "")),
        ])
        #expect(try await result(agent, "bees", model).0 == "two")
        #expect(await model.requests[2].prompt == "Fix this: too short")

        let never = Scripted { $0.wants == Review.shape ? .answer(Review(isGood: false, problem: "?")) : .answer("again") }
        #expect(try await result(agent, "bees", never).0 == "again")
        #expect(await never.requests.count == 7)
    }

    @Test func fallsBackWhenARequirementFails() async throws {
        let agent = #Agent("careful") { (word: String) in
            let answer = try await attempt {
                let found = try await look(word)
                try require(found == "<yes>", "Not a yes")
                return "sure"
            } otherwise: {
                return try await ask("What about \(word)?")
            }
            return answer
        }
        #expect(try await result(agent, "yes").0 == "sure")
        #expect(try await result(agent, "no", Scripted([.answer("maybe")])).0 == "maybe")
    }

    @Test func anAgentIsAStepOfAnother() async throws {
        let inner = #Agent("inner") { (word: String) in
            try await look(word)
        }
        let outer = #Agent("outer") { (words: [String]) in
            for word in words {
                let found = try await inner(word)
                try await note(found)
            }
        }
        #expect(try await result(outer, ["a", "b"]).1 == ["<a>", "<b>"])
    }

    @Test func laterChangesThatNeedAnEarlierResultAskLater() async throws {
        let agent = #Agent("table") { (day: String) in
            let number = try await book(day)
            try await note("Table \(number)")
        }
        let log = ToolLog()
        let world = World("test", models: [:]).faking(note, log).faking(book, log, returning: "12")
        let run = try await world.start(agent, "Tue")
        #expect(run.question?.changes.map(\.tool) == ["book"])
        #expect(run.question?.isComplete == false)
        let next = try await world.approve(run)
        #expect(next.question?.changes.first?.input == "Table 12")
        #expect(next.question?.isComplete == true)
        #expect(try await world.approve(next).status == .done)
    }

    @Test func readsThatDoNotDependOnEachOtherRunTogether() async throws {
        let agent = #Agent("fan") { (words: [String]) in
            for word in words {
                let found = try await look(word)
                try await note(found)
            }
        }
        let now = Locked(0), most = Locked(0)
        let world = World("test", models: [:]).faking(note, ToolLog()).providing(look) { word in
            let count = now.with { $0 += 1; return $0 }
            most.with { $0 = max($0, count) }
            try await Task.sleep(for: .milliseconds(30))
            now.with { $0 -= 1 }
            return word
        }
        let run = try await world.start(agent, (1 ... 20).map(String.init))
        #expect(run.question?.changes.count == 20)
        #expect(most.with { $0 } == 8)
    }

    @Test func anIndexPastTheEndFailsWithItsLine() async throws {
        let agent = #Agent("second") { (words: [String]) in
            try await look(words[1])
        }
        let run = try await World("test", models: [:]).faking(look, ToolLog(), returning: "").start(agent, ["one"])
        #expect(run.failure?.problem == "There is no item 1 in this list")
        #expect((run.failure?.line ?? 0) > 0)
    }

    @Test func theSourceIsKept() {
        #expect(schoolLetter.source.contains("for date in letter.dates"))
        #expect(schoolLetter.blueprint.file == "SwarmTests/Fixtures.swift")
    }
}
