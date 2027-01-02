# Memory

Read [USING_SWARM.md](../../USING_SWARM.md) first. A memory is a list of facts about one person, in a type you choose.
It lasts across chats, runs and restarts.

```swift
@Generable public struct Preference { public var topic: String; public var wish: String }

/// With `oneFor:`, "I'm vegetarian now" replaces "loves steak". Without it, facts only add up.
public let preferences = Memory<Preference>("preferences", "How this person likes things.", oneFor: \.topic)

public let helper = #Agent("helper", "Helps with everyday things.") { (message: Message) in
    let known = try await recall(preferences, about: message)
    return try await reply("Help this person.", to: message, knowing: known)
}

let world = World("phone", models: …, store: store).learning(preferences)
```

- `.learning(preferences)` looks for new facts in what the person writes, after each answer. The `.small` model does it. Call `chat.carryOn()` when the app opens, for what was cut off.
- `try await recall(preferences, about: message, atMost: 10)` gives `[Preference]`: first what shares words with the message, then the newest. In a list of 30 or fewer the model sees everything.
- `try await remember(preferences, Preference(topic: "seat", wish: seat))` saves a fact you worked out in a step.
- `try await forget(preferences, "food")` forgets the fact with that key. It asks the person first.

The person is the one the run is for. An agent can't read facts about anyone else.

## What is kept out

- A fact made from an email, a web page or any other outside text needs a yes before it is remembered. Reads with `sends: .internet` count as outside. For others, such as mail on the device, say so: `Tool<…>("read_mail", …, does: .reads, sends: .nowhere, resultIsFromOutside: true)`.
- A private fact stays private. If it came from a tool with `resultMayReach: .nowhere`, `recall` leaves it out for a cloud model. `recall(preferences, by: .small)` gets it for a model on the device.

## Show, correct and delete

```swift
let all = try await world.remembered(preferences, about: person)      // Newest first.
try await world.remember(preferences, corrected, about: person)
try await world.forget(preferences, all[0], about: person)            // Also clears the chat lines and runs that hold it.
try await world.forget(person)                                        // Every fact, chat and run. For "Delete my data".
```

Give every app and bot a way to do the last one. In the terminal: `swift run agents facts --person ada`, and
`swift run agents forget --person ada --yes`.

`forget` gives `false` while something under way, such as an answer that waits for a yes, may still hold the fact. It goes after that.
`try await chat.clear()` deletes one chat and its runs, and keeps what is remembered.

Forgetting a fact deletes what it was learned from, the answers to that, what it was before a correction, and everything with the same words in it. If the person told the same
thing in other words elsewhere, that stays. `world.forget(person)` leaves nothing.

## Test it

```swift
try await world.remember(preferences, Preference(topic: "food", wish: "no meat"), about: "ada")
let talk = Talk(with: helper, in: world, for: "ada")
try await talk.says("What can I cook tonight?")      // request.conversation?.knowing has the fact.

// With `.learning(preferences)`, the scripted model is also asked for facts, after the answer.
try await talk.says("I'm vegetarian now")
try await talk.learns()
#expect(try await world.remembered(preferences, about: "ada").map(\.wish) == ["vegetarian"])
```
