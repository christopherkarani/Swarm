import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let word = letter.reply ?? (try await findClash("Tue")) // ERROR: may skip it
    try await textSam(word)
}
