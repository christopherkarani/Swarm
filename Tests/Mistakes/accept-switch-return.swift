import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    switch letter.kind {
    case .bill: return "a"
    default: return "b"
    }
}
