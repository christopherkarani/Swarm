import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    async let one = findClash("Tue")
    async let two = findClash("Wed")
    try await textSam("\(try await one) \(try await two)")
}
