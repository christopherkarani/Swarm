import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    if letter.pages > 1, try await findClash("Tue") == "x" { // ERROR: its own `let`
        try await textSam("hi")
    }
}
