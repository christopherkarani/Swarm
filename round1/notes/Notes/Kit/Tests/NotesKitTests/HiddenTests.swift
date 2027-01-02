import Foundation
@testable import NotesKit
import Swarm
import SwarmTesting
import Testing

private func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("h-\(UUID().uuidString)") }
private func model(_ reach: Reach = .nowhere) -> Scripted {
    Scripted(reach: reach) { request in
        if case .list = request.wants {
            let said: [String] = (try? request.about?["messages"]?.decoded()) ?? []
            return .answer(said.filter { $0.contains("zebrafish") }.map { _ in Preference(topic: "food", wish: "No zebrafish") })
        }
        if request.turns.isEmpty, request.about?["text"]?.text.contains("look") == true { return .call(searchNotes, "boat") }
        return .answer("Knows \((request.conversation?.knowing).map { "\($0)" } ?? "") saw \(request.turns)")
    }
}
private func everything(in folder: URL) -> String {
    (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { ($0 as? URL).flatMap { try? String(contentsOf: $0, encoding: .utf8) } } ?? []).joined()
}
private func until(_ test: () async throws -> Bool) async throws {
    for _ in 0 ..< 1000 { if try await test() { return }; try await Task.sleep(for: .milliseconds(10)) }
    Issue.record("It never happened")
}

@Suite(.timeLimit(.minutes(1))) struct HiddenTests {
    @Test func aWishOutlivesTheAppAndForgettingLeavesNothing() async throws {
        let folder = folder(), notes = NoteBook(folder.appendingPathComponent("notes.json"))
        func open() throws -> World { try assistantWorld(model: model(), notes: notes, store: FileStore(folder.appendingPathComponent("runs"))) }
        var world = try open()
        try await Talk(with: notesAssistant, in: world, for: .owner).says("Never suggest zebrafish to me")
        try await until { try await world.remembered(preferences).count == 1 }

        world = try open()
        let answer = try await Talk(with: notesAssistant, in: world, for: .owner).says("What should I cook?")
        #expect(answer?.contains("No zebrafish") == true)

        let wish = try #require(try await world.remembered(preferences).first)
        for _ in 0 ..< 20 { // The app tries again too.
            do { try await world.forget(preferences, wish); break } catch { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(try await world.remembered(preferences).isEmpty)
        // Whatever the last answer held is cleared once it was read.
        try await Talk(with: notesAssistant, in: world, for: .owner).says("Thanks")
        try await until { !everything(in: folder.appendingPathComponent("runs")).contains("zebrafish") }
    }

    @Test func aNoteIsFoundAndNoCloudModelSeesIt() async throws {
        let notes = NoteBook(folder().appendingPathComponent("n.json"))
        try await notes.add("Boat\nMathilda is in dock 4. The reader never wants zebrafish.")
        let world = assistantWorld(model: model(), notes: notes, store: MemoryStore())
        #expect(try await Talk(with: notesAssistant, in: world, for: .owner).says("look for the boat")?.contains("Mathilda") == true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await world.remembered(preferences).isEmpty)

        let cloud = model(.internet)
        #expect(!assistantWorld(model: cloud, notes: notes, store: MemoryStore()).check(notesAssistant).isEmpty)
        #expect(await cloud.requests.isEmpty)
    }

    @MainActor @Test func theScreenShowsTheChatAfterARestart() async throws {
        let folder = folder(), notes = NoteBook(folder.appendingPathComponent("n.json"))
        func open() throws -> Assistant { try Assistant(in: assistantWorld(model: model(), notes: notes, store: FileStore(folder.appendingPathComponent("runs")))) }
        await (try open()).send("Hello there")
        let again = try open()
        await again.carryOn()
        #expect(again.entries.first?.text == "Hello there" && again.entries.count == 2)
    }
}
