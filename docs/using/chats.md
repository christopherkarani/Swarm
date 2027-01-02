# Chats

Read [USING_SWARM.md](../../USING_SWARM.md) first. A chat agent takes a `Message` and returns a `String`. The same agent
works in an app, in a bot and in a terminal.

```swift
public let shopHelper = #Agent("shop_helper", "Answers a shop's customers.") { (message: Message) in
    return try await reply("Help this customer. Use only what the tools say.",
                           to: message, with: [findOrder, refund], atMost: 6)
}
```

`reply` works as `pursue` does, also without tools, and the model sees what was said before: for its own answers, that is what
the agent returned, and not what `reply` wrote. The first text is your instructions: the
person never sees it. `knowing:` adds anything else the model should know. The order is `to:, knowing:, with:, atMost:`. Put other steps around it as in any agent,
such as an `ask(…, as: Topic.self, by: .small)` and a `switch` that answer each topic differently. `message.text` and
`message.images` are what the person sent.

## In an app

```swift
let chat = world.chat("kitchen", with: shopHelper)     // The same id is the same chat, also after a restart.
for try await update in chat.send("Where is my order?") {
    switch update {
    case .text(let soFar): show(soFar)                 // Grows while the model writes. Replace what you showed before.
    case .question(let question): ask(question)        // Changes that wait for a yes.
    case .done(let answer): finish(answer)
    case .paused(let why): note(why)                   // Saved for later.
    }
}
```

- `chat.answer(question, .yes)` gives the same updates. Take a yes from a button, or from the exact word. Never let a model decide what counts as a yes.
- `chat.carryOn()` finishes what was open when the app last closed. Call it when the chat appears.
- `chat.lines()` is everything said so far. `chat.clear()` deletes it.
- A failed answer throws a `Failure`, and the chat goes on with the next message. Over a limit, `send` throws a `ChatLimit` whose text can be shown.

## On a server

```swift
let world = World("shop", models: …, store: store)
    .asking(refund, of: "owner")                       // The customer never sees this question.
    .limiting(messagesPerDay: 40, dollarsPerMonth: 50) // For each person, and for everyone together.

// When a message arrives. The service's own id keeps one that is delivered twice from being answered twice.
try await world.receive(Message(text), in: "shop-\(customer)", of: shopHelper, from: Person(customer), id: messageID)
// In every process. It answers the chats and carries on the runs.
try await Worker(world, agents: [shopHelper]).run()
```

`FileStore` and `PostgresStore` keep chats. [Examples/Shop](../../Examples/Shop) is a whole server.

## What to expect

- Every answer is a run of its own, and it keeps the conversation it was shown. `why` and `replay` work on it.
- Messages are answered in order. Those that arrive while an answer is being made are answered together.
- A chat can go on for years. When it gets too long for the model, Swarm shows the newest messages as they were and the older ones as a list of facts. `.small` writes those after an answer is out.
- While a question waits for a yes, the chat goes on, and the model knows what is still open.
- What came from a tool with `resultMayReach: .nowhere` is left out of what a cloud model sees.
- `wait(days: 3)` also works in a chat agent. A server carries on in time. A phone carries on when the app next runs.

## Test it

```swift
let talk = Talk(with: shopHelper, in: world)           // `world` has a Scripted model and faked tools.
try await talk.says("Order 1182 never came. I want my money back.")
#expect(talk.waitingFor(refund)?.cents == 2000)
#expect(talk.asked == "owner")
#expect(try await talk.answers(.yes) == "You get your money back.")
```

In `Scripted { request in … }`, `request.about?["text"]` is the message, `request.conversation?.past` what was said
before, and `request.turns` the tools used for this answer. For agents that wait, give the world a clock:
`world.using(clock)`, `clock.advance(days: 3)`, `try await talk.goesOn()`.

By hand, `swift run agents chat shop_helper` opens the chat in a terminal. With a message after it, it prints JSON.
