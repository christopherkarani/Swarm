import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let half = letter.pages / 2 // ERROR: `/` can't be used
    return half
}
