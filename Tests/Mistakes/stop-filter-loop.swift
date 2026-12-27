import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    for date in letter.dates.filter({ $0.day == "Tue" }) { // ERROR: Methods can't run in a step
        try await addEvent(date)
    }
}
