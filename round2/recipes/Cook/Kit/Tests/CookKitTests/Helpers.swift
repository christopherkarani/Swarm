@testable import CookKit
import Foundation
import Swarm
import SwarmTesting
import Synchronization

func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("cook-\(UUID().uuidString)") }

func store(_ recipes: [Recipe] = [.sample], alarm: (any Alarm)? = nil, clock: TestClock? = nil) async throws -> KitchenStore {
    let kitchen = if let clock { try KitchenStore(folder(), alarm: alarm, now: { clock.now }) } else { try KitchenStore(folder(), alarm: alarm) }
    for recipe in recipes { try await kitchen.save(recipe) }
    return kitchen
}

/// A model that must not be needed.
let noModel = Scripted(reach: .nowhere) { _ in throw ModelError.misconfigured("Apple Intelligence is turned off") }

func talk(_ kitchen: KitchenStore, _ model: Scripted = noModel, clock: TestClock = TestClock()) -> Talk {
    Talk(with: cookAlong, in: World("test", models: [.standard: SteadyModel(model)]).cooking(with: kitchen).using(clock), for: .owner)
}

func sorted(_ kind: WishKind, _ lines: [Int] = [], recipe: String? = nil) -> Scripted {
    Scripted([.answer(Sorted(kind: kind, recipe: recipe, lines: lines))], reach: .nowhere)
}

let soup = Recipe(id: "soup", title: "Tomato Soup", serves: nil, ingredients: ["1 kg tomatoes", "2 onions"], steps: ["Chop the onions.", "Next, add the tomatoes and simmer for 30 to 40 minutes.", "Bake at 180 °C for 10 minutes, then rest for 5 min. Serve."])

final class AlarmLog: Alarm {
    private let all = Mutex<(set: [String], cancelled: Int)>(([], 0))
    func set(_ timer: KitchenTimer) async { all.withLock { $0.set.append(timer.label) } }
    func cancel(_ ids: [String]) async { all.withLock { $0.cancelled += ids.count } }
    var set: [String] { all.withLock { $0.set } }
    var cancelled: Int { all.withLock { $0.cancelled } }
}
