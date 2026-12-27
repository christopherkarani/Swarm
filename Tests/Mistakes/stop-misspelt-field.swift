import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    for date in letter.dats { // SWIFT: has no member 'dats'
        try await addEvent(date)
    }
}
