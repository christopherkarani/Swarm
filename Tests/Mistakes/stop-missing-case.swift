import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    switch letter.kind { // SWIFT: must be exhaustive
    case .bill: try await textSam("hi")
    }
}
