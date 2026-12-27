import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let clash = try await attempt { return try await findClash("Tue") } otherwise: { return nil }
    try await attempt { try await textSam(clash ?? "") } otherwise: { try await textSam("no") }
    return try await attempt { return clash ?? "" } otherwise: { return "x" }
}
