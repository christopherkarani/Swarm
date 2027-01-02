# Using Swarm

This page is all you need to write an agent. It is for people and for coding agents.

An **agent** is a list of steps written as ordinary Swift. A **tool** is a promise about something the
agent can do, with no code in it. A **World** is one place the agent runs: an app, a server or a test. It
supplies the models and the code behind each tool. A **run** is one use of an agent, saved after every step.

## A whole agent

```swift
import Swarm

@Generable public struct Letter {
    /// Every date the letter mentions.
    public var dates: [SchoolDate]
    public var summary: String
}

@Generable public struct SchoolDate {
    public var title: String
    /// Such as 2027-01-31.
    public var day: String
}

public let findClash = Tool<String, String?>("find_clash", "What is already on one day.", does: .reads, sends: .nowhere)
public let addEvent = Tool<SchoolDate, Nothing>("add_event", "Adds one calendar event.", does: .changes, sends: .nowhere)
public let textSam = Tool<String, Nothing>("text_sam", "Texts Sam.", does: .changes, sends: .internet)

public let schoolLetter = #Agent("school_letter", "Puts a letter's dates on the calendar.") { (text: String) in
    let letter = try await ask("Read this school letter.", about: text, as: Letter.self)
    for date in letter.dates {
        if let clash = try await findClash(date.day) {
            try await textSam("\(date.title) is on the same day as \(clash)")
        }
        try await addEvent(date)
    }
    return letter.dates.count
}
```

```swift
let world = World("server", models: [.standard: Claude(apiKey: key)], store: store)
    .providing(findClash) { day in try await calendar.clash(on: day) }
    .providing(addEvent) { date in try await calendar.add(date); return Nothing() }
    .providing(textSam) { text in try await sms.send(text); return Nothing() }

var run = try await world.start(schoolLetter, text)
if let question = run.question {          // Every change it is about to make, in one list.
    show(question.changes)
    run = try await world.approve(run)    // Makes exactly those changes.
}
print(run.output)                         // Int?
```

## What a step can be

| Write | For |
|---|---|
| `let x = try await tool(input)` | One tool call. A tool takes one value, or none if its input is `Nothing` |
| `try await ask("…", about: value, as: T.self, by: .small)` | One model reply. Without `as:` it is a `String`. With `long: .inPieces` it reads `about:` in parts when that is too long for the model, cut at the ends of lines and sentences, so put the question itself in the prompt |
| `try await pursue("goal", about: value, with: [a, b], atMost: 8, as: T.self)` | A model picks tools until it is done |
| `try await reply("…", to: message, with: [a, b], atMost: 8)` | The next answer in a chat. See [Chats](docs/using/chats.md) |
| `recall(memory, about: message)`, `remember(memory, fact)`, `forget(memory, "food")` | Facts about a person that last. See [Memory](docs/using/memory.md) |
| `try await wait(days: 3)`, or `hours:`, `minutes:`, `until: date` | Pauses the run. It is saved meanwhile |
| `let x = total(prices)` | An ordinary function of yours, for anything Swift can work out |
| `try await otherAgent(input)` | Another agent as one step |
| `if`, `if let`, `guard`, `switch`, `for … in list`, `for i in 1...3`, `return` | As in Swift |
| `let xs = try await collect(list) { item in … return x }` | The same steps for each item. Gives the results in order. To leave some out, write `collect(list, as: T.self)` and return `nil` |
| `try await improve(draft, atMost: 3) { draft in … }` | Rework a value up to 3 times. Return the new one, or `nil` to keep it. The third version isn't looked at again |
| `let x = try await attempt { return … } otherwise: { return nil }` | Fall back when a tool, a model or a `require` fails. A model that is busy or switched off pauses the run instead. With `OnDevice().failingAtOnce()` in the `World`, `attempt` catches that too. `otherwise` isn't told why, so a tool whose failure matters returns it as a value |
| `try require(condition, "why")` | Stop here, or fall to `otherwise` |

Inside a step you can use fields, `list[0]`, `.count`, `.isEmpty`, `.first`, `.last`, string interpolation,
`== != < > <= >= && || ! ?? + - *`, `a ? b : c`, constants from outside, and `Type(field: value)` with every
field written out.

You can't use `var`, `while`, methods, closures such as `.map`, computed properties, `do`/`catch` or `print`, because
every step is saved as data. The compiler names each of these and says what to write. **Put sums, sorting, matching
and formatting in an ordinary function next to the agent, and call it:**

```swift
func cheapest(_ offers: [Offer], _ count: Int) -> [Offer] { Array(offers.sorted { $0.cents < $1.cents }.prefix(count)) }
```

Such a function has a name that no other function has (otherwise: "ambiguous use"), takes and returns the types below, isn't `async`, may throw to stop the agent, gives the same answer for the same input, and
touches nothing outside. Files, network, the clock and random numbers belong in a tool.

`return` inside `attempt`, `collect` and `improve` gives that block's value. It doesn't end the agent. To do that, write
`return try await attempt { … return "sent" } otherwise: { … return "failed" }`.

`by:` picks a kind of model: `.small` for quick sorting, `.standard`, or `.careful` for hard judgement. The World
says which model each one is.

Prefer plain steps to `pursue`. Use `pursue` only when you can't know the order of the work in advance.

An agent that takes nothing starts with `{ (_: Nothing) in`. One that needs several values takes a `@Generable` struct.

## Types

- `@Generable` goes on a struct, or on `enum Kind: String` with plain cases. Write `Kind.bill` as `.bill`.
- `///` comments on fields are what the model reads. Use them to say what a field should hold.
- Built in: `String`, `Int`, `Double`, `Bool`, `Date` and `URL` (`import Foundation`), `Image`, lists, optionals and `Nothing`.
- Make a field optional when the answer may be missing. A model fills in a required field even if it has to guess.

## Tools

- `does: .changes` if anything outside the run is different afterwards: adding, sending, deleting, paying.
- `sends: .internet` if the input leaves this device or server, even for a search.
- `resultMayReach: .nowhere` for private results. They then can't reach a cloud model, and `check` proves it.
- A change should throw only when it was certainly not made. After a timeout, throw `OutcomeUnknown()`.
- Pass `happened:` to `providing` if you can look up whether a change was made. A crash in the middle of it then
  settles itself. If it throws, it is asked again in a minute. Without it, a person is asked.
- `afterCrash: .sendAgain` is for a change that does no harm twice, such as a chat message. Never for a payment.
- `.requiring(refund) { refund, context in … throw … }` looks at a change before anyone is asked, and again right before it is
  made. If it throws, nobody is asked, and a model in `reply` or `pursue` reads why.
- For services with idempotency keys: `.providing(pay) { bill, context in … context.key … }`. `context.person`
  is who the run is for.

## Rules of a World

- Changes ask first, and run one at a time. After a no, the run ends without them as `.failed`, with
  `run.failure?.saidNo`, and `attempt` doesn't catch that. In a chat the model hears of the no and answers.
  `.allowing(addEvent)` lets one go ahead without asking. `.askingFirst(health)` asks before a read. `.asking(refund, of: owner)` asks someone else.
- A question shows the tool's `about` and every field as it is, so write fields for that person: `amount: "20.00 EUR"` and not
  `cents: 2000`. Your code sees a change only after the yes. What must be right before that, work out in a step and `require` it.
- The input and results may go where the World's own models are, and nowhere else. `mayReach:` changes that.
- `.limiting(messagesPerDay: 40, dollarsPerMonth: 50)` stops runaway cost. Model replies are counted when they arrive, so those
  under way at the limit still come on top.
- `world.check(agent)` returns every problem with its line and fix. `start` runs it for you.
- `world.facts(agent)` says what an agent can change, read and send, before it runs.

## Test without a model

```swift
import SwarmTesting
import Testing

let log = ToolLog()
let model = Scripted([.answer(Letter(dates: [SchoolDate(title: "Trip", day: "2027-01-31")], summary: "A trip"))])
let world = World("test", models: [.standard: model])
    .faking(findClash, log, returning: nil).faking(addEvent, log).faking(textSam, log)

let run = try await world.startAnswering(.yes, schoolLetter, "Dear all…")
#expect(run.output == 1)
#expect(await log.inputs(of: addEvent).map(\.title) == ["Trip"])
```

- Reads and model replies that don't depend on each other run together, also in `collect` and `for`. With several, decide
  by the request: `Scripted { request in request.about?.text == "a" ? .answer("yes") : .answer(3) }`. `request.prompt` is
  your instruction, `request.about` the material, and `request.turns` what was done so far in `pursue`.
- In `pursue`, `.call(tool, input)` makes the model use a tool. `.fail(.refused("why"))` makes the reply fail.
- A tool that fails: `.faking(sendEmail, log) { _ in throw SomeError() }`.
- A crash in the middle of a change: throw `OutcomeUnknown()` from a fake after it did its work, then `world.resume(run)`. A
  restart: make a second `World` with the same store, and go on there.
- `Scripted` stands for a cloud model. For one on the device, write `Scripted([…], reach: .nowhere)`. With `dollarsPerReply: 8` it
  costs something, to test a limit.

## Commands

`swift run swarm-cli new MyAgents` makes a package with an agent, a test and these commands. They print JSON.

| Command | What it does |
|---|---|
| `swift run agents check` | Problems, with line and fix, and what each agent can do |
| `swift run agents run <agent> '<input>' --scripted '{"replies": […], "tools": {"find_clash": [null]}}'` | A run that touches nothing real |
| `swift run agents run <agent> '<input>'` | A real run |
| `swift run agents why <run> [event or tool]` | Only what led to the end, to one event, or to each use of a tool |
| `swift run agents show <run>` | Everything that happened |
| `swift run agents chat <agent> '<text>' --chat <id>`, then `chats <id>` | Says one thing in a chat, and shows all of it |
| `swift run agents facts --person <id>` | What is remembered about a person |
| `swift run agents replay <run>` | What your edited agent would have done in that run |
| `swift run agents unfinished`, then `resume <run>` | Finds and carries on runs that were cut off, from 30 seconds after the cut |
| `swift run agents intents [file]` | App Intents for your agents, for the app target |
| `swift run agents mcp` | The same, as MCP tools |

To fix a bad run: `why`, edit, `check`, `replay`, then add a test with the same replies.

## On a server

```swift
import SwarmServer

let store = PostgresStore(client)                       // a PostgresClient from PostgresNIO
try await store.prepare()
let world = World("server", models: …, store: store).providing(…)

// When a request comes in. The same id twice makes one run.
let id = try await world.create(schoolLetter, text, for: Person(user.id), id: request.id)
// What someone has to decide, and their answer.
let questions = try await world.questions(for: Person(user.id))
try await world.answer(question.id, .yes, by: Person(user.id))   // .accepted, .stale or .notAllowed
// In every server process, with all your agents. Returns after SIGTERM, with every run saved.
// `telling` hears of each question, result, failure and long pause at least once, and with the same `news.id` if twice.
let telling = world.telling { news in
    if case .question(let question) = news.kind { try await mail(news.person, question.changes.map(\.summary), key: news.id) }
}
try await Worker(telling, agents: [schoolLetter]).run()
```

A server that dies loses nothing: another one carries its runs on after 30 seconds, and a change that was under
way is looked up or asked about. It is never just made again. A run keeps the steps it started with, so a deploy
doesn't change runs under way.

On an iPhone or Mac, `import SwarmApple` and use `OnDevice()` as a model. It is Apple's own, and nothing leaves the device.
Older devices take 4,096 tokens in all: `OnDevice(holding: 4096)` shows how an agent does there, and `check` warns when its
instructions and tools take too much of that. Swarm shortens old tool results by itself. An app with a screen and Shortcuts is
`swift run swarm-cli new Letters --app`. See [iPhone and Mac apps](docs/using/iphone.md).
With `--voice` the agent is talked to. See [Voice](docs/using/voice.md).

A bot is `swift run swarm-cli new Shop --bot telegram` (or `whatsapp`, which also answers the phone). See [Bots](docs/using/bots.md).

`FileStore(folder)` does the same for several processes on one machine. `OpenAICompatible(url:model:)` connects
to other services and to models on your own machine.
