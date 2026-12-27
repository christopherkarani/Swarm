import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let word: String // ERROR: Give this `let` its value
    if letter.pages > 1 { word = "long" } else { word = "short" }
    try await textSam(word)
}
