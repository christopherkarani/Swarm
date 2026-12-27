import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    return max(letter.pages, 3) // ERROR: Call it in an ordinary function
}
