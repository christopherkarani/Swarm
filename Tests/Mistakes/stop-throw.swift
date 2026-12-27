import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    if letter.pages > 3 { throw CancellationError() } // ERROR: require
    try await textSam("hi")
}
