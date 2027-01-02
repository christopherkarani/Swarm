import Foundation
import Swarm

@Generable struct Wish { var topic: String; var wish: String }
let wishes = Memory<Wish>("wishes", "What this person likes.", oneFor: \.topic)

let stop_remember_type = #Agent("x") { (text: String) in
    try await remember(wishes, text) // SWIFT: cannot convert value of type 'String'
    return text
}
