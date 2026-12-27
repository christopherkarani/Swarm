import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let reply = letter.reply
    if let reply { try await textSam(reply) }
}
