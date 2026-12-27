import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let names = ["a": 1] // ERROR: Move it into an ordinary function
    try await textSam("\(names.count)")
}
