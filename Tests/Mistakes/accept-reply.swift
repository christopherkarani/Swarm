import Foundation
import Swarm

let accept_reply = #Agent("x") { (message: Message) in
    let found = try await findClash(message.text)
    if found.isEmpty { return try await reply("Help.", to: message) }
    return try await reply("Help \(sam).", to: message, knowing: found, with: [findClash, addEvent], atMost: 4, by: .small)
}
