import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    var total = 0 // ERROR: has no `var`
    total += 1
    try await textSam("\(total)")
}
