import Foundation
import Swarm

let agent = #Agent("a") { (_: Nothing) in try await today() }
