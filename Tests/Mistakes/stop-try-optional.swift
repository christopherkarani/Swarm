import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let clash = try? await findClash("Tue") // ERROR: attempt
    try await textSam(clash ?? "")
}
