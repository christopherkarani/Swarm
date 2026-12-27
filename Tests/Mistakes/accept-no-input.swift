import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let day = try await today()
    return day
}
