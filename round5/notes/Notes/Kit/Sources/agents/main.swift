import Foundation
import NotesKit
import Swarm
import SwarmCommands

// For checks and for typing to the assistant in Terminal. The app has its own, in App/World.swift.
#if canImport(FoundationModels)
import SwarmApple
let model: any Model = OnDevice()
#else
// A model on this machine, such as one that Ollama runs. The assistant refuses models anywhere else.
let model: any Model = OpenAICompatible(url: URL(string: "http://localhost:11434/v1")!, model: ProcessInfo.processInfo.environment["LOCAL_MODEL"] ?? "llama3.2")
#endif

let folder = URL(fileURLWithPath: ".swarm")
let assistant = try Assistant(in: folder.appendingPathComponent("runs"), model: model, notes: NoteBook(folder.appendingPathComponent("notes.json")))

await Commands(assistant.world, agents: [notesHelper], sources: URL(fileURLWithPath: "..")).main()
