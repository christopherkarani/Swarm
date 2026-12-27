import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    try await pursue("Plan.", about: letter, with: [findClash]) // SWIFT: atMost
}
