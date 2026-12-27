import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    letter.summary // ERROR: isn't used
    try await textSam("hi")
}
