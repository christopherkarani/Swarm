import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    try await pursue("Plan it.", about: letter, with: [findClash, addEvent], atMost: 4)
}
