import Foundation
import Swarm

let accept_wait = #Agent("x") { (when: Date) in
    try await wait(until: when)
    for day in 1...3 { try await wait(days: day) }
    try await wait(hours: 2)
    try await textSam("Now")
}
