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
@MainActor private func until(_ test: () async throws -> Bool) async throws {
    for _ in 0 ..< 1000 { if try await test() { return }; try await Task.sleep(for: .milliseconds(10)) }
    Issue.record("It never happened")
}

@Suite(.timeLimit(.minutes(1))) @MainActor struct HiddenTests {
    private func open(_ folder: URL, _ model: Scripted = model()) async throws -> Assistant {
        let app = try Assistant(notesWorld(model: model, store: FileStore(folder.appendingPathComponent("runs")), notes: Notebook(folder.appendingPathComponent("notes.json"))))
        await app.open()
        return app
    }
    @Test func aWishOutlivesTheAppAndForgettingLeavesNothing() async throws {
        let folder = folder()
        var app = try await open(folder)
        _ = await app.send("Never suggest zebrafish to me")
        await app.learned()
        #expect(app.known.count == 1)
        app = try await open(folder)
        _ = await app.send("What should I cook?")
        #expect(app.bubbles.last?.text.contains("No zebrafish") == true)
        await app.learned()
        let wish = try #require(app.known.first)
        try await until { await app.forget(wish) }
        #expect(app.known.isEmpty)
        _ = await app.send("Thanks")
        try await until { !everything(in: folder.appendingPathComponent("runs")).contains("zebrafish") }
    }
    @Test func aNoteIsFoundAndNoCloudModelSeesIt() async throws {
        let folder = folder(), notes = try Notebook(folder.appendingPathComponent("notes.json"))
        try await notes.save(Note(text: "Boat\nMathilda is in dock 4. The reader never wants zebrafish."))
        let app = try await open(folder)
        _ = await app.send("look for the boat")
        #expect(app.bubbles.last?.text.contains("Mathilda") == true)
        await app.learned()
        #expect(app.known.isEmpty)
        let cloud = model(.internet)
        do {
            let world = try notesWorld(model: cloud, store: MemoryStore(), notes: notes)
            #expect(!world.check(notesAssistant).isEmpty)
        } catch {}
        #expect(await cloud.requests.isEmpty)
    }
    @Test func theScreenShowsTheChatAfterARestart() async throws {
        let folder = folder()
        _ = await (try open(folder)).send("Hello there")
        let again = try await open(folder)
        #expect(again.bubbles.first?.text == "Hello there" && again.bubbles.count == 2)
    }
}
