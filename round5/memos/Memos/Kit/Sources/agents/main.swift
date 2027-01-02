import Foundation
import MemosKit
import Swarm
import SwarmCommands

#if canImport(FoundationModels)
import SwarmApple
let model: any Model = OnDevice()
#else
// A model on this machine, such as Ollama. The agent refuses any other.
let model: any Model = OpenAICompatible(url: URL(string: "http://localhost:11434/v1")!, model: "llama3.2", holds: 4096)
#endif

/// Prints instead of adding.
struct Printed: RemindersList {
    func count(ofMemo code: String) -> Int { 0 }
    func add(_ list: TodoList) { for one in list.tasks { print(one.task, one.when ?? "") } }
}

// For checks and runs in Terminal, where a memo's `file` is a text file with its words. The app has its own World, in App/World.swift.
let once = OnceOnly(Printed(), remembering: URL(fileURLWithPath: ".swarm/added.json"))
let here = try memoWorld("this machine", model: model, store: FileStore(URL(fileURLWithPath: ".swarm/runs")), reminders: once) { memo in
    try String(contentsOfFile: memo.file, encoding: .utf8)
}

// `check` also looks at the App Intents in the app.
await Commands(here, agents: [memoTasks], sources: URL(fileURLWithPath: "..")).main()
