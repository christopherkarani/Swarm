import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    print("starting") // ERROR: already recorded in the run
    try await textSam("hi")
}
