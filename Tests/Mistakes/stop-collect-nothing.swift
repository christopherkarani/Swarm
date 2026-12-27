import Foundation
import Swarm

let agent = #Agent("agent") { (letters: [Letter]) in
    let clashes = try await collect(letters) { letter in // SWIFT: 
        let clash = try await findClash(letter.summary)
        try await textSam(clash)
    }
    return clashes.count
}
