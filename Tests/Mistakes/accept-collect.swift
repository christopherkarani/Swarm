import Foundation
import Swarm

let agent = #Agent("agent") { (letters: [Letter]) in
    let clashes = try await collect(letters, as: String.self) { letter in
        guard let first = letter.dates.first else { return nil }
        return try await findClash(first.day)
    }
    let titles = try await collect(clashes) { try await findClash($0) }
    return titles.count
}
