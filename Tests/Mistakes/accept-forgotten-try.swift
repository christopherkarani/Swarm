import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let clash = findClash("Tue")
    try await textSam(clash)
}
