import Foundation
import Swarm

let agent = #Agent("agent") { (letter: Letter) in
    try await sendMail("hi") // SWIFT: cannot find 'sendMail' in scope
}
