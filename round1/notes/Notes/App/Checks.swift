import Foundation
import NotesKit
import Swarm
import SwarmApple

/// Run on the device when the app starts with `--check`. They use Apple's real model, and notes that aren't the person's.
let checks: [DeviceCheck] = [
    DeviceCheck("finds an answer in the notes") {
        let world = try await trial()
        return try await say("Who serviced the boiler?", in: world).contains("Kim")
    },
    DeviceCheck("tries another word") {
        let world = try await trial()
        return try await say("When was our heating looked after?", in: world).contains("May")
    },
    DeviceCheck("remembers how the person likes things") {
        let world = try await trial()
        _ = try await say("I'm vegetarian, so never suggest meat.", in: world)
        for _ in 0 ..< 60 {
            if try await !world.remembered(preferences).isEmpty { return true }
            try await Task.sleep(for: .seconds(1))
        }
        return false
    },
]

private func trial() async throws -> World {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let notes = NoteBook(folder.appendingPathComponent("notes.json"))
    try await notes.add("Boiler\nServiced in May by Kim. Next time in November.")
    try await notes.add("Lasagne\nPasta, spinach, ricotta. 40 minutes at 180 degrees.")
    return try assistantWorld(model: OnDevice(), notes: notes, store: FileStore(folder.appendingPathComponent("runs")))
}

private func say(_ text: String, in world: World) async throws -> String {
    for try await update in world.chat("check", with: notesAssistant).send(text) {
        if case .done(let answer) = update { return answer }
    }
    return ""
}
