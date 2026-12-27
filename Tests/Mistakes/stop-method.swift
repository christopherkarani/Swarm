import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    try await textSam(letter.summary.uppercased()) // ERROR: Move `letter.summary.uppercased()` into an ordinary function
}
