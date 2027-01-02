import Foundation
import NotesKit
import Swarm
import SwarmCommands

// For checks, and to type to the assistant with a model on this machine, such as Ollama. The app uses Apple's model instead.
// A cloud model doesn't work here on purpose: `check` then says that the notes may not reach it.
let settings = ProcessInfo.processInfo.environment
let local = OpenAICompatible(
    url: URL(string: settings["LOCAL_MODEL_URL"] ?? "http://localhost:11434/v1/chat/completions")!,
    model: settings["LOCAL_MODEL"] ?? "qwen3", holds: 4096
)
let folder = URL(fileURLWithPath: ".swarm")
let notes = NoteBook(folder.appendingPathComponent("notes.json"))
if try await notes.all().isEmpty {
    try await notes.add("Boiler\nServiced in May by Kim, 0171 555 0182. Next time in November.")
    try await notes.add("Lasagne\nPasta, spinach, ricotta. 40 minutes at 180 degrees.")
}
let here = try assistantWorld(model: local, notes: notes, store: FileStore(folder.appendingPathComponent("runs")))

await Commands(here, agents: [notesAssistant], sources: URL(fileURLWithPath: "..")).main()
