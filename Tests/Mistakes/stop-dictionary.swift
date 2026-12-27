import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let names = ["a": 1] // ERROR: Move it into a Tool
    try await textSam("\(names.count)")
}
