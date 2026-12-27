import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    repeat { // ERROR: can't loop without a limit
        try await textSam("hi")
    } while letter.pages > 1
}
