import Foundation
import SchoolLettersKit
import Swarm
import SwarmCommands

#if canImport(FoundationModels)
import SwarmApple
let model: any Model = OnDevice()
#else
/// Letters never leave the device, so there is no cloud model to fall back to. Use `--scripted` here.
struct NoModel: Model {
    let reach = Reach.nowhere
    let holds: Int? = 4096
    func reply(to request: ModelRequest) async throws -> ModelReply { throw ModelError.misconfigured("Apple's model is only on a Mac or an iPhone. Use --scripted") }
}
let model: any Model = NoModel()
#endif

/// Only prints. The app has the real calendar, in App/World.swift.
struct Printed: DayBook {
    func entries(on day: Day) async throws -> [Entry] { [] }
    func has(_ key: String, on day: Day) async throws -> Bool { false }
    func add(_ entry: Entry, key: String, unless isThere: @Sendable ([Entry]) -> Bool) async throws { print("\(entry.day.written) \(entry.title)") }
}

let here = try World.letters("this machine", model: model, store: FileStore(URL(fileURLWithPath: ".swarm/runs")), calendar: Printed(), phone: { Phone(Date()) }, reading: { _ in throw Failure(problem: "Photos are read in the app") })

// `check` also looks at the App Intents in the app.
await Commands(here, agents: [schoolLetter], sources: URL(fileURLWithPath: "..")).main()
