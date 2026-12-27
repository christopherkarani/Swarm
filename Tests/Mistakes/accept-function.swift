import Foundation
import Swarm

enum Words { static func join(_ a: String, _ b: String?) -> String { a + (b ?? "") } }
func shout(_ text: String) -> String { text.uppercased() }
func busiest(_ days: [Day], after count: Int) throws -> Day? { days.dropFirst(count).first }

let agent = #Agent("agent") { (letter: Letter) in
    try await textSam(shout(letter.summary))
    if let day = try busiest(letter.dates, after: 1) { try await addEvent(day) }
    return Words.join(shout(letter.summary), letter.reply)
}
