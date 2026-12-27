import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let better = try await improve(letter.summary, atMost: 2) { text in
        let isGood = try await ask("Good?", about: text, as: Bool.self)
        if isGood { return nil }
        return try await ask("Fix it.", about: text)
    }
    return better
}
