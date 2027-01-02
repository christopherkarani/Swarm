import Foundation
import Swarm

let stop_wait_seconds = #Agent("x") { (text: String) in
    try await wait(seconds: 5) // SWIFT: no exact matches in call
    return text
}
