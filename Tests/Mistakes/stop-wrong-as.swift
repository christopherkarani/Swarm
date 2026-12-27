import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let count = try await ask("Count.", about: letter, as: Data.self) // SWIFT: conform to 'Generable'
    return "x"
}
