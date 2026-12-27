import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    try await attempt {
        try require(letter.pages < 3, "Too long")
        return try await findClash("Tue")
    } otherwise: {
        return try await ask("Shorten this.", about: letter)
    }
}
