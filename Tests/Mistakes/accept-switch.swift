import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    switch letter.kind {
    case .bill: try await textSam("bill")
    case .card, .letter: try await textSam("other")
    }
}
