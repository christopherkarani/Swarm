import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    let titles = letter.dates.map { $0.title } // ERROR: Methods can't run in a step
    try await textSam(titles[0])
}
