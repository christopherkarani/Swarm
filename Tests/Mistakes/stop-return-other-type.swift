import Foundation
import Swarm

let limit = Data()
let agent = #Agent("agent") { (letter: Letter) in
    return limit // ANYWHERE: Generable
}
