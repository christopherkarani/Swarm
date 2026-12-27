import Foundation
import Swarm

func go() async throws -> String { try await World("w", models: [:]).start(agent, 3).output ?? "" } // SWIFT: cannot convert value of type
let agent = #Agent("a") { (text: String) in try await findClash(text) }
