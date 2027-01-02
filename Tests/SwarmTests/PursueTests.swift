@testable import Swarm
import SwarmTesting
import Testing

private let openLetter = #Agent("open_letter") { (photo: Photo) in
    try await pursue("Put the dates on the calendar, then text Sam.", about: photo, with: [findClash, addEvent, textSam], atMost: 5)
}

@Suite struct PursueTests {
    private let trip = NewEvent(title: "Trip", day: "Tue", note: nil)

    @Test func usesToolsUntilItAnswers() async throws {
        let model = Scripted([.call(findClash, "Tue"), .use([("add_event", try Value(encoding: trip)), ("text_sam", "Trip on Tue")]), .answer("Added one date")])
        let log = ToolLog(), world = fakeWorld(log, model)
        let run = try await world.start(openLetter, Photo(text: "…"))
        #expect(run.question?.changes.map(\.tool) == ["add_event", "text_sam"])
        #expect(run.question?.isComplete == false)
        #expect(await model.requests.count == 2)
        let done = try await world.approve(run)
        #expect(done.output == "Added one date")
        let last = try #require(await model.requests.last)
        #expect(last.turns.map { $0.results.map(\.text) } == [["\"dentist\""], ["Done.", "Done."]])
        #expect(await log.uses.map(\.tool) == ["find_clash", "add_event", "text_sam"])
    }

    @Test func theModelHearsAboutANo() async throws {
        let model = Scripted([.call(addEvent, trip), .answer("Then I won't")])
        let run = try await fakeWorld(ToolLog(), model).startAnswering(.no, openLetter, Photo(text: "…"))
        #expect(run.output == "Then I won't")
        #expect(await model.requests.last?.turns.first?.results.first?.text == "The person said no to add_event")
    }

    @Test func mistakesGoBackToTheModel() async throws {
        let model = Scripted([.use([("add_event", ["title": "Trip"]), ("delete_all", nil)]), .answer("Sorry")])
        let log = ToolLog()
        let run = try await fakeWorld(log, model).start(openLetter, Photo(text: "…"))
        #expect(run.output == "Sorry")
        #expect(await model.requests.last?.turns.first?.results.map(\.text) == ["Wrong input: `day` is missing.", "There is no tool called delete_all."])
        #expect(await log.uses.isEmpty)
    }

    @Test func stopsAtItsLimit() async throws {
        let model = Scripted { _ in .call(findClash, "Tue") }
        let run = try await fakeWorld(ToolLog(), model).start(openLetter, Photo(text: "…"))
        #expect(run.failure?.problem == "The goal wasn't met in 5 replies")
        #expect(await model.requests.count == 5)
        #expect(await model.requests.last?.mustAnswer == true)
    }

    @Test func aBusyModelPausesTheRun() async throws {
        let model = Scripted { _ in .fail(.unavailable("overloaded", retryAfter: 120)) }
        let run = try await fakeWorld(ToolLog(), model).start(openLetter, Photo(text: "…"))
        #expect(run.status == .stopped)
        #expect(run.saved.wakeAt! > run.saved.startedAt.addingTimeInterval(60))
    }
}
