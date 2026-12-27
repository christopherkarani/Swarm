import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let clash = try await attempt { return try await findClash("Tue") } otherwise: { return nil }
    try await attempt { try await textSam(clash ?? "") } otherwise: { try await textSam("no") }
    return try await attempt { return clash ?? "" } otherwise: { return "x" }
}

let place = Tool<String, Day?>("place", "A day.", does: .reads, sends: .nowhere)
let optional = #Agent("agent") { (letter: Letter) in
    let day = try await attempt { return try await place("Tue") } otherwise: { return nil }
    guard let day else { return "none" }
    return day.title
}
