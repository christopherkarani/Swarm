import Foundation
import Swarm

let inner = #Agent("i") { (day: String) in try await findClash(day) }
let outer = #Agent("o") { (days: [String]) in
    for day in days { try await textSam(try await inner(day)) }
}
