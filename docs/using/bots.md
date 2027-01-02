# Bots

Read [USING_SWARM.md](../../USING_SWARM.md) and [chats.md](chats.md) first. A bot is a chat agent, connected to a messaging service.

```sh
swift run swarm-cli new Shop --bot telegram     # or whatsapp, which can also answer the phone
```

That writes the agent, the server, a test, a Dockerfile and `compose.yaml` with Postgres. The README it writes says how to
get a token and a key, and how to put the bot on a server. The whole server is this:

```swift
import SwarmBots

let telegram = Telegram(token: environment["TELEGRAM_TOKEN"]!)
try await Bots(world, on: [telegram], agent: shopHelper, owner: "telegram:1001").run()   // Until SIGTERM.
```

`/id` to the bot says which id to write as `owner:`. People are `Person("telegram:<their id>")`, and so are their chats.

## What it does by itself

- **Changes**: the owner gets each one with Yes and No buttons, and the customer hears that someone was asked. A change that
  the customer decides is `world.asking(cancelOrder, of: .whoeverAsks)`. Without an owner, each person decides about their own.
- Tell the bot what can't be right with `.requiring(refund) { … throw … }`. The owner is then not asked at all.
- **The owner answers instead**: with `/chats`, or "Answer myself" under a question. What the owner writes then goes to the
  customer, and the agent is silent in that chat and reads along. `/done` gives the chat back.
- **Writing live**: the answer appears while it is written. The person can stop it, and what they saw is the answer.
- **Pictures and voice notes**: pictures reach the agent as `message.images`. For voice, pass
  `listening: .openAI(apiKey:)`, or your own `Listening { voice in text }`. Without it the bot asks for writing.
- **Limits**: the starter takes 50 messages a day from each person and spends 20 dollars a month on the model. Change that with
  `world.limiting(…)`, and what people then hear with `words.tooManyToday` and `words.overBudget`.
- **`/delete`**, or "Delete my data": after a yes, deletes the chat, its runs and everything remembered about the person.

`words:` changes what the bot says by itself:

```swift
var words = Bots.Words()
words.hello = "Karibu! How can I help?"
```

## What to expect

- Every message gets its answer, also when the process is killed or the service is away. A message that arrives twice is
  answered once. If the process dies between sending a message and noting that it was sent, that message is sent again.
- Run as many processes as you like. One is connected, and another takes over about 12 seconds after it dies.
- Telegram calls nobody's server: the bot asks for news. It needs no address, no certificate and no open port.
- Text in Markdown arrives formatted. Long answers arrive in parts.
- It answers private chats. In groups it is silent.

## WhatsApp

```swift
let whatsapp = WhatsApp(token: …, number: "<phone number ID>", appSecret: …, verifyToken: "<your own words>", template: (name: "news", language: "en"))
try await Bots(world, on: [whatsapp], agent: shopHelper, owner: "whatsapp:254700000001", port: 8080).run()
```

- Meta calls your server, so it needs a domain with HTTPS. The starter's `compose.yaml` has Caddy for that.
- **24 hours**: people can be written to only that long after their last message. Later, the template is sent, and questions and
  answers wait until they write. Without one they wait silently, with a warning in the log. `/questions` shows open ones again.
- Since October 2026 answers cost money after the first 1,000 a month for each number. `limiting` doesn't count that.
- Answers arrive at once when they are done, with "typing…" before. They can't be stopped, and there are at most 10 buttons.
- People with a username may have an id such as `whatsapp:US.1349…` in place of their number.

## Phone calls

`Bots(…, phone: Phone(openAIKey: …, webhookSecret: …, about: "You answer the phone of a small shop."))` answers calls that your phone
provider sends to OpenAI. OpenAI's voice talks. Questions and changes go to the same agent, in the chat `phone:<number>`. A change
is asked of the owner in writing, and the caller hears that. A caller's number can be forged, so never let it unlock
anything. If the process dies during a call, that call gets no more answers.

## Test it

```swift
let telegram = TelegramStandIn()                       // from SwarmTesting. No token, no network.
let bots = Bots(world, on: [Telegram(token: "1:test", transport: telegram.transport)], agent: shopHelper, owner: "telegram:1001")
let running = Task { try await bots.run() }
defer { running.cancel() }

telegram.says("I want my money back for 1182", from: 555)
try await telegram.waits(for: "Yes", to: 1001)         // A message or a button, or it throws and says what came.
telegram.taps("Yes", as: 1001)
try await telegram.waits(for: "on its way", to: 555)
```

WhatsApp has `WhatsAppStandIn(port:)` with the same calls. `sends(voice:from:)` and `sends(photo:saying:from:)` send those, `fails(next: 3)` makes Telegram fail, and `repeats(next: 5)`
delivers updates again.

To look into an answer: `swift run bot chats telegram:555`, then `why <run>`, and after a fix `replay <run>`.
