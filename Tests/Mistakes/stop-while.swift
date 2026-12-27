import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    while letter.pages > 1 { // ERROR: can't loop without a limit
        try await textSam("hi")
    }
}
