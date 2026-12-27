import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let clash = try await lookUp("Tue") // ANYWHERE: declare a Tool: let myTool
    try await textSam(clash)
}
