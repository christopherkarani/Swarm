import Foundation
import Swarm

let stop_reply_text = #Agent("x") { (text: String) in
    return try await reply("Help.", to: text) // SWIFT: cannot convert value of type 'String' to expected argument type 'Message'
}
