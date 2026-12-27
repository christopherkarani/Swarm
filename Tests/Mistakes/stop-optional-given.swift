import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    try await textSam(letter.reply) // SWIFT: must be unwrapped
}
