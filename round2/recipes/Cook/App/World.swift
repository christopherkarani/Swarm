import CookKit
import Foundation
import Swarm
import SwarmApple

/// Recipes, the place in them and the timers are kept in the kitchen's own file. What was said is only kept while the app is open:
/// an answer that the app's end cut off isn't worth finishing later, and nobody has to wait for it on the next start.
/// The model is Apple's own, so nothing leaves the device. Without Apple Intelligence everything but free questions still works.
let world = World("phone", models: [.small: model, .standard: model], store: MemoryStore()).cooking(with: kitchen)
private let model = SteadyModel(OnDevice(seconds: 12))

private let opened: (KitchenStore, String?) = {
    let alarm = NotificationAlarm()
    do {
        return (try KitchenStore(URL.applicationSupportDirectory.appendingPathComponent("com.example.cook"), alarm: alarm), nil)
    } catch {
        return (try! KitchenStore(URL.temporaryDirectory.appendingPathComponent("cook"), alarm: alarm), "Your recipes can't be opened now, and changes won't be kept. Close the app and open it again.")
    }
}()
let kitchen = opened.0
let kitchenProblem = opened.1
