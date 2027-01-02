import Foundation
import Swarm

public let whoDidIt = #Agent("who_did_it", "Reads a long book.") { (book: String) in
    let names = try await ask("List everyone in it.", about: book, as: [String].self, long: .inPieces)
    return try await ask("Who of \(names) did it?", about: book, by: .small, long: .inPieces)
}
