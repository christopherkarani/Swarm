import Foundation
@testable import Swarm
import SwarmTesting
import Testing

@Suite struct RunTests {
    @Test func oneQuestionCoversEverything() async throws {
        let log = ToolLog(), world = fakeWorld(log)
        let run = try await world.start(schoolLetter, Photo(text: "…"))
        let question = try #require(run.question)
        #expect(question.isComplete)
        #expect(question.changes.map(\.tool) == ["add_event", "add_event", "text_sam"])
        #expect(question.changes[0].input["note"] == "Same day: dentist")
        #expect(await log.uses.allSatisfy { $0.tool == "find_clash" })

        let done = try await world.approve(run)
        #expect(done.status == .done)
        #expect(done.output == 2)
        #expect(done.changes.count == 3)
        #expect(await log.inputs(of: addEvent).map(\.title) == ["Trip", "Play"])
        #expect(await log.inputs(of: textSam) == ["Two dates"])
    }

    @Test func aStaleTapDoesNothing() async throws {
        let log = ToolLog(), world = fakeWorld(log)
        let run = try await world.start(schoolLetter, Photo(text: "…"))
        let id = try #require(run.question?.id)
        #expect(try await world.answer(id, .yes, by: "someone else") == .notAllowed)
        #expect(try await world.answer(id, .yes) == .accepted)
        #expect(try await world.answer(id, .yes) == .stale)
        #expect(try await world.answer(id, .no) == .stale)
        _ = try await world.resume(run)
        #expect(try await world.answer(id, .yes) == .stale)
        #expect(await log.inputs(of: textSam).count == 1)
    }

    @Test func aDifferentOutcomeAsksAgain() async throws {
        let log = ToolLog()
        let clash = Locked("dentist")
        let world = fakeWorld(log).faking(findClash, log) { _ in clash.with { $0 } }
        let run = try await world.start(schoolLetter, Photo(text: "…"))
        clash.with { $0 = "optician" }
        // The first event was approved as it was shown. The second would now be different.
        let again = try await world.approve(run)
        #expect(again.status == .waiting)
        #expect(again.changes.count == 1)
        #expect(again.question?.changes.first?.input["note"] == "Same day: optician")
        #expect(again.question?.id != run.question?.id)
        #expect(try await world.approve(again).status == .done)
        #expect(await log.inputs(of: addEvent).count == 2)
    }

    @Test func sayingNoFailsTheRunWithoutChanges() async throws {
        let log = ToolLog(), world = fakeWorld(log)
        let run = try await world.decline(world.start(schoolLetter, Photo(text: "…")))
        #expect(run.status == .failed)
        #expect(run.failure?.problem.contains("said no") == true)
        #expect(await log.inputs(of: addEvent).isEmpty)
    }

    @Test func aRunMovesBetweenHosts() async throws {
        let log = ToolLog(), store = MemoryStore()
        let server = fakeWorld(log, store: store), phone = fakeWorld(log, store: store)
        let run = try await server.start(schoolLetter, Photo(text: "…"))
        let copy = try Value.decoder.decode(SavedRun.self, from: Value.encoder.encode(run.saved))
        #expect(copy.events.count == run.events.count)
        #expect(copy.question?.id == run.question?.id)
        #expect(try await phone.approve(run).output == 2)
        #expect(await log.uses.count(where: { $0.tool == "text_sam" }) == 1)
    }

    /// Stops the run after every possible event, as a crash would, and checks that nothing is ever done twice.
    @Test func aCrashAnywhereRepeatsNoChange() async throws {
        let full = try await fakeWorld(ToolLog()).startAnswering(.yes, schoolLetter, Photo(text: "…"))
        for length in 1 ..< full.events.count {
            let cut = Array(full.events.prefix(length))
            let already = cut.compactMap { if case .returned(_, _, true) = $0.fact { $0.step } else { nil } }.count
            let isCutOff = if case .began? = cut.last?.fact { true } else { false }
            let log = ToolLog(), store = MemoryStore(), world = fakeWorld(log, store: store)
            var saved = full.saved
            saved.events = cut
            try await store.create(saved)
            var run = try await world.resume(Run<Int>(saved))
            if isCutOff {
                #expect(run.question?.kind == .didItHappen)
                #expect(await log.uses.isEmpty)
            }
            while run.status == .waiting { run = try await world.approve(run) }
            #expect(run.output == 2, "cut after \(length)")
            let made = await log.uses.count(where: { $0.tool != "find_clash" })
            #expect(made == 3 - already - (isCutOff ? 1 : 0), "cut after \(length)")
        }
    }

    @Test func aHostThatCanLookUpAChangeDoesNotAsk() async throws {
        for happened in [true, false] {
            let log = ToolLog(), tries = Locked(0)
            let world = fakeWorld(log).allowing(addEvent, textSam)
                .providing(textSam, happened: { _ in happened ? Nothing() : nil }) { _ in
                    if tries.with({ $0 += 1; return $0 }) == 1 { throw OutcomeUnknown() }
                    return Nothing()
                }
            let run = try await world.start(schoolLetter, Photo(text: "…"))
            #expect(run.status == .done)
            #expect(tries.with { $0 } == (happened ? 1 : 2))
        }
    }

    @Test func saysItHappenedOrNot() async throws {
        for answer in [Answer.yes, .no] {
            let tries = Locked(0)
            let world = fakeWorld(ToolLog()).allowing(addEvent, textSam).providing(textSam) { _ in
                if tries.with({ $0 += 1; return $0 }) == 1 { throw OutcomeUnknown() }
                return Nothing()
            }
            let run = try await world.start(schoolLetter, Photo(text: "…"))
            #expect(run.question?.kind == .didItHappen)
            #expect(run.question?.changes.first?.tool == "text_sam")
            #expect(try await world.answer(run.question!.id, answer) == .accepted)
            #expect(try await world.resume(run).status == .done)
            #expect(tries.with { $0 } == (answer == .yes ? 1 : 2))
        }
    }

    @Test func onlyOneProcessWorksOnARun() async throws {
        let store = MemoryStore(), world = fakeWorld(ToolLog(), store: store)
        let run = try await world.start(schoolLetter, Photo(text: "…"))
        let lease = try #require(await store.claim(run.id, for: 60))
        await #expect(throws: StoreError.busy(run.id)) { try await world.resume(run) }
        await store.release(lease)
        #expect(try await world.approve(run).status == .done)
    }

    @Test func stopsCleanlyAndGoesOn() async throws {
        let store = MemoryStore(), log = ToolLog(), signal = StopSignal()
        let slow = fakeWorld(log, store: store).stopping(on: signal).allowing(addEvent, textSam).providing(addEvent) { _ in
            signal.stop("Shutting down", within: 5)
            try await Task.sleep(for: .milliseconds(50))
            return Nothing()
        }
        let run = try await slow.start(schoolLetter, Photo(text: "…"))
        #expect(run.status == .stopped)
        #expect(run.changes.count == 1) // The change under way was finished and saved.
        let next = try await fakeWorld(log, store: store).allowing(addEvent, textSam).resume(run)
        #expect(next.output == 2)
        #expect(await log.inputs(of: addEvent).map(\.title) == ["Play"])
    }

    @Test(.timeLimit(.minutes(1))) func aPassedDeadlineLeavesTheChangeUnknown() async throws {
        let store = MemoryStore(), signal = StopSignal()
        let stuck = fakeWorld(ToolLog(), store: store).stopping(on: signal).allowing(addEvent, textSam).providing(addEvent) { _ in
            signal.stop("Shutting down", within: 0.05)
            try await Task.sleep(for: .seconds(600))
            return Nothing()
        }
        let run = try await stuck.start(schoolLetter, Photo(text: "…"))
        #expect(run.status == .stopped)
        let next = try await fakeWorld(ToolLog(), store: store).allowing(addEvent, textSam).resume(run)
        #expect(next.question?.kind == .didItHappen)
    }

    @Test func cancellingATaskSavesTheRun() async throws {
        let store = MemoryStore()
        let world = fakeWorld(ToolLog(), store: store).providing(findClash) { _ in try await Task.sleep(for: .seconds(600)); return nil }
        let task = Task { try await world.start(schoolLetter, Photo(text: "…")) }
        try await Task.sleep(for: .milliseconds(100))
        task.cancel()
        let run = try await task.value
        #expect(run.status == .stopped)
        #expect(await store.ready(limit: 9) == [run.id])
    }

    @Test func aFailedReadCanBeRetried() async throws {
        let isDown = Locked(true)
        struct Down: Error {}
        let world = fakeWorld(ToolLog()).providing(findClash) { _ in if isDown.with({ $0 }) { throw Down() }; return nil }
        let run = try await world.start(schoolLetter, Photo(text: "…"))
        #expect(run.failure?.problem.contains("find_clash failed") == true)
        #expect((run.failure?.line ?? 0) > 0)
        isDown.with { $0 = false }
        #expect(try await world.retry(run).status == .waiting)
    }

    @Test func aWrongReplyIsAskedForAgainOnce() async throws {
        let model = Scripted([.value(["dates": []]), .answer(twoDates)])
        let run = try await fakeWorld(ToolLog(), model).start(schoolLetter, Photo(text: "…"))
        #expect(run.status == .waiting)
        #expect(await model.requests.last?.correction == "`summary` is missing")
    }
}
