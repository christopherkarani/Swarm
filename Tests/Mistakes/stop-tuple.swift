import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let (a, b) = (letter.pages, letter.summary) // ERROR: one name
    try await textSam("\(a) \(b)")
}
