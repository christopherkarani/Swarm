import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let word = letter.pages > 1 ? "long" : "short"
    try await textSam(word)
}
