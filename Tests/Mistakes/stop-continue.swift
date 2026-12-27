import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    for date in letter.dates {
        if date.day == "Tue" { continue } // ERROR: aren't steps
        try await addEvent(date)
    }
}
