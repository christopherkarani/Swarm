import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    guard let first = letter.dates.first else { return "none" }
    return first.title
}
