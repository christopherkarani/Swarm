import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    switch letter.pages {
    case let count where count > 3: try await textSam("long") // ERROR: plain cases
    default: try await textSam("short")
    }
}
