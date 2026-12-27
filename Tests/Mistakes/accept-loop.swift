import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    for date in letter.dates {
        try await addEvent(date)
    }
}
