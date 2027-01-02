import Foundation
import Swarm

@Generable struct Wish { var topic: String; var wish: String }
let wishes = Memory<Wish>("wishes", "What this person likes.", oneFor: \.topic)

let stop_forget_nothing = #Agent("x") { (text: String) in
    try await forget(wishes) // SWIFT: missing argument
    return text
}
