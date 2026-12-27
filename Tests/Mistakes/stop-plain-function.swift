import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let clash = try await lookUp("Tue") // ANYWHERE: Only a Tool or another agent can be a step
    try await textSam(clash)
}
