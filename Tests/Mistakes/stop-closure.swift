import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let shout = { (text: String) in text } // ERROR: closure can't be saved
    try await textSam(shout("hi"))
}
