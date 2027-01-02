import Foundation
import LettersKit
import Swarm
import SwarmCommands

#if canImport(FoundationModels)
import SwarmApple
let model: any Model = OnDevice()
#else
/// Letters stay on the device, so there is no cloud model to fall back to. Use `--scripted` here.
struct NoModel: Model {
    let reach = Reach.nowhere
    let holds: Int? = 4096
    func reply(to request: ModelRequest) async throws -> ModelReply { throw ModelError.refused("This needs Apple's model, on a Mac or an iPhone") }
}

let model: any Model = NoModel()
#endif

// For checks and runs in Terminal. The app has its own World, in App/World.swift.
let here = try World("this machine", models: [.standard: model], mayReach: .nowhere, store: FileStore(URL(fileURLWithPath: ".swarm/runs")))
    .providing(lookAtClock) { Today(day: Day(Date(), in: .current), dayFirst: true) }
    .providing(whatsOn) { _ in [] }
    .providing(addEvent) { event in
        print("\(event.day) \(event.starts ?? "") \(event.title)")
        return Nothing()
    }

// `check` also looks at the App Intents in the app.
await Commands(here, agents: [schoolLetter], sources: URL(fileURLWithPath: "..")).main()
