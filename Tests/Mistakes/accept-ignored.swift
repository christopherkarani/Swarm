import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    _ = try await findClash("Tue")
    let _ = try await findClash("Wed")
}
