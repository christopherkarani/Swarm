import Foundation
import LettersKit
import Swarm
import SwarmCommands
#if canImport(FoundationModels)
import SwarmApple

let model = OnDevice()   // A real letter stays on this Mac too.
#else
/// There is no private model here. Use `run --scripted`, which brings its own replies.
struct NoModel: Model {
    let reach = Reach.nowhere
    func reply(to request: ModelRequest) async throws -> ModelReply { throw ModelError.misconfigured("Use --scripted here. Apple's model needs a Mac or an iPhone") }
}

let model = NoModel()
#endif

/// Prints instead of adding. The app has the real calendar, in App/World.swift.
struct Printed: DateBook {
    func entries(from start: Date, to end: Date) async throws -> [Entry] { [] }
    func add(_ title: String, _ span: Span, key: String) async throws { print("\(span.start.formatted(.iso8601)) \(title)") }
}

// For checks and runs with written replies.
let here = try World("this machine", models: [.standard: model], store: FileStore(URL(fileURLWithPath: ".swarm/runs")))
    .using(Printed())

// `check` also looks at the App Intents in the app.
await Commands(here, agents: [schoolLetter], sources: URL(fileURLWithPath: "..")).main()
