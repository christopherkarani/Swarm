import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let word = if letter.pages > 1 { "long" } else { "short" } // ERROR: condition ? a : b
    try await textSam(word)
}
