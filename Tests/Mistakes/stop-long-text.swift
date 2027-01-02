import Foundation
import Swarm

let stop_long_text = #Agent("x") { (book: String) in
    return try await ask("Who did it?", about: book, long: "in pieces") // SWIFT: cannot convert value of type 'String'
}
