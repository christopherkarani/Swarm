@testable import Swarm
import SwarmTesting
import Testing

extension Letter { var headline: String { dates[0].title } }

private let health = Tool<String, String>("health", "Reads health data.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
private let search = Tool<String, String>("web_search", "Searches the web.", does: .reads, sends: .internet)
private let note = Tool<String, Nothing>("note", "Writes a note.", does: .changes, sends: .nowhere)

private func world(_ reach: Reach, mayReach: Reach? = nil) -> World {
    let model = Scripted(reach: reach) { _ in .answer("fine") }
    return World("test", models: [.standard: model], mayReach: mayReach)
        .faking(health, ToolLog(), returning: "72 bpm").faking(search, ToolLog(), returning: "found").faking(note, ToolLog())
}

@Suite struct CheckTests {
    @Test func namesEverythingThatIsMissing() async throws {
        let bare = World("server", models: [:])
        let problems = bare.check(schoolLetter)
        #expect(problems.map(\.problem) == [
            "server has no model for .standard", "server doesn't provide find_clash", "server doesn't provide add_event",
            "server doesn't provide add_event", "server doesn't provide text_sam",
        ])
        #expect(problems.allSatisfy { $0.line > 0 && !$0.fix.isEmpty })
        await #expect(throws: Problems.self) { try await bare.start(schoolLetter, Photo(text: "")) }
    }

    @Test func catchesWhatTheCompilerCannotSee() {
        let agent = #Agent("odd") { (photo: Photo) in
            let letter = try await ask("Read.", about: photo, as: Letter.self)
            try await note(letter.headline)
        }
        #expect(world(.nowhere).check(agent).first?.problem == "Letter.headline is computed, so a saved step can't read it")
    }

    @Test func aPrivateResultCannotReachACloudModel() {
        let agent = #Agent("pulse") { (day: String) in
            let pulse = try await health(day)
            return try await ask("Is this normal?", about: pulse)
        }
        #expect(world(.nowhere).check(agent).isEmpty)
        #expect(world(.internet).check(agent).first?.problem == "the .standard model sends this to the internet, and it may go nowhere")
    }

    @Test func aPrivateResultCannotLeakThroughAChoice() {
        let agent = #Agent("leak") { (day: String) in
            let pulse = try await health(day)
            if pulse == "72 bpm" { return try await search("calm") }
            return try await search("not calm")
        }
        #expect(world(.internet).check(agent).count == 2)
    }

    @Test func onAPhoneNothingLeavesUnlessYouSaySo() {
        let agent = #Agent("search") { (words: String) in try await search(words) }
        #expect(world(.nowhere).check(agent).count == 1)
        #expect(world(.nowhere, mayReach: .internet).check(agent).isEmpty)
        #expect(world(.internet).check(agent).isEmpty)
    }

    @Test func theSameRuleHoldsWhileRunning() {
        let agent = #Agent("pulse") { (day: String) in
            let pulse = try await health(day)
            return try await ask("Is this normal?", about: pulse)
        }
        var run = SavedRun(id: "r", person: .owner, agent: agent.blueprint, input: "Tue", startedAt: .now)
        guard case .perform(let work) = next(run, world(.internet).rules), case .read(let call)? = work.first else { Issue.record("no read"); return }
        run.events.append(Event(run, .returned("72 bpm", call: call, change: false), at: call.step))
        guard case .fail(let failure) = next(run, world(.internet).rules) else { Issue.record("it leaked"); return }
        #expect(failure.problem.contains("sends this to the internet"))
    }

    @Test func aPersonSeesWhatLeaves() async throws {
        let model = Scripted(reach: .nowhere) { _ in .answer(twoDates) }
        let world = fakeWorld(ToolLog(), model, mayReach: .nowhere)
        let run = try await world.start(schoolLetter, Photo(text: "…"))
        #expect(run.question?.changes.map(\.leaves) == [false, false, true])
    }

    @Test func factsAreKnownBeforeARun() {
        let facts = fakeWorld(ToolLog()).facts(schoolLetter)
        #expect(facts.changes == ["add_event", "text_sam"])
        #expect(facts.reads == ["find_clash"])
        #expect(facts.leaves.map(\.by) == ["the .standard model", "text_sam"])
        #expect(facts.leaves.map(\.afterYes) == [false, true])
        #expect(facts.fewestReplies == 1 && facts.mostReplies == 1)

        let looped = #Agent("many") { (words: [String]) in
            for word in words { _ = try await ask("Explain.", about: word) }
            for _ in 1 ... 3 { _ = try await ask("Again?") }
        }
        #expect(world(.nowhere).facts(looped).mostReplies == nil)
    }

    @Test func dataCannotBringItsOwnTools() throws {
        #expect(throws: Problems.self) { try Agent<Photo, Int>(schoolLetter.blueprint, allowing: [findClash, addEvent]) }
        let loaded = try Agent<Photo, Int>(schoolLetter.blueprint, allowing: [findClash, addEvent, textSam])
        #expect(loaded.blueprint == schoolLetter.blueprint)
    }

    @Test func fingerprints() {
        #expect(SHA256.hash([]).map { $0 < 16 ? "0" + String($0, radix: 16) : String($0, radix: 16) }.joined() == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(SHA256.hash(Array(String(repeating: "a", count: 119).utf8)).count == 32)
        let one = #Agent("x") { (word: String) in try await ask("Hi", about: word) }
        let two = #Agent("x") { (word: String) in
            // A comment and another line.
            try await ask("Hi", about: word)
        }
        #expect(one.blueprint.fingerprint == two.blueprint.fingerprint)
    }
}
