import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let place = letter.dates.first?.place ?? "home"
    try await textSam(place)
}
