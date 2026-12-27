import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let one = try await findClash("Tue"), two = try await findClash("Wed")
    return one + two
}
