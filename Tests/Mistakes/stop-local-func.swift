import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    func greet() -> String { "hi" } // ERROR: Move this next to the agent
    try await textSam(greet())
}
