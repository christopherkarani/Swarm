import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    try await addEvent("Trip") // SWIFT: cannot convert value of type 'String'
}
