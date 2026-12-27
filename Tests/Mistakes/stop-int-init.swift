import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let pages = Int(letter.summary) ?? 0 // ERROR: Do conversions in a Tool
    return pages
}
