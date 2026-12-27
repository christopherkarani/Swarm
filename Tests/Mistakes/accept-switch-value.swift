import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    switch letter.kind {
    case .bill: try await findClash("Tue")
    default: try await today()
    }
}
let output: Agent<Letter, String> = agent
