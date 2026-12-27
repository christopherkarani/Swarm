import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    if let reply = letter.reply, !reply.isEmpty { try await textSam(reply) }
}
