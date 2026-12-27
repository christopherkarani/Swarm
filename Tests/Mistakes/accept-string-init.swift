import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    try await textSam(String(letter.pages))
}
