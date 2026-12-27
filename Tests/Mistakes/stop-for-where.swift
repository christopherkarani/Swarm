import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    for date in letter.dates where date.day == "Tue" { // ERROR: Put this condition in an `if`
        try await addEvent(date)
    }
}
