import Foundation
import Swarm

@Generable public struct Wish { public var topic: String; public var wish: String }
public let wishes = Memory<Wish>("wishes", "What this person likes.", oneFor: \.topic)

public let remembering = #Agent("remembering", "Uses every word for memory.") { (message: Message) in
    let known = try await recall(wishes, about: message, atMost: 5, by: .small)
    let all = try await recall(wishes)
    if all.count > 50 { try await forget(wishes, known[0].topic) }
    let wish = try await ask("What do they want?", about: message.text, as: Wish?.self)
    if let wish { try await remember(wishes, wish) }
    return try await reply("Help.", to: message, knowing: known)
}
