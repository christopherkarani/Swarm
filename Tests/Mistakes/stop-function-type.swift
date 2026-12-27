import Foundation
import Swarm

func upper(_ data: Data) -> Data { data }
let some = Data()
let agent = #Agent("agent") { (letter: Letter) in
    let one = upper(some) // ANYWHERE: Generable
    try await textSam("hi")
}
