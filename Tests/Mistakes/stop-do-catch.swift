import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    do { // ERROR: otherwise:
        try await textSam("hi")
    } catch {
        try await textSam("no")
    }
}
