import Foundation
import NotesKit
import Swarm
import SwarmCommands

// Only models on this machine: the assistant refuses any other.
#if canImport(FoundationModels)
import SwarmApple
let model: any Model = OnDevice()
#else
let model: any Model = OpenAICompatible(url: URL(string: "http://localhost:11434/v1/chat/completions")!, model: "qwen3")
#endif

// For checks and chats in Terminal, with notes of its own. The app has its own World, in App/World.swift.
let folder = URL(fileURLWithPath: ".swarm")
let notes = try Notebook(folder.appendingPathComponent("notes.json"))
if notes.notes.isEmpty { try notes.save(Note(text: "Boiler\nServiced in May by Kim. Next time in two years.")) }
let here = try notesWorld("this machine", model: model, store: FileStore(folder.appendingPathComponent("runs")), notes: notes)

await Commands(here, agents: [notesAssistant], sources: URL(fileURLWithPath: "..")).main()
