# iPhone and Mac apps

Read [USING_SWARM.md](../../USING_SWARM.md) first. For a chat on a screen, read [chats.md](chats.md) too.

```sh
swift run swarm-cli new Letters --app
```

That writes an Xcode project, an agent with tests in `Kit`, a screen, the calendar, a Shortcut and checks for a real
iPhone. Agents and tool declarations import only `Swarm`, so their tests run without a phone.

## One World

```swift
import SwarmApple

let world = World("phone", models: [.small: OnDevice(), .standard: OnDevice()], store: runs)   // runs: a FileStore in Application Support
    .providing(addEvent, happened: { date, context in … }) { date, context in … }
```

The screen and the Shortcuts use the same one. An app can be closed in the middle of a change. With `happened:` Swarm looks
up whether it was made, and without it the person is asked.

Apple's model is small and takes words literally. "A few words that start with a verb" gave tasks called "call" and "buy": also say
what has to be in it, such as "with the person and the thing it is about". It copies examples and makes up what it is asked for, so let
it quote the source, and let a function drop what isn't there and work out dates and sums. Run `--check` early.

## On a screen

```swift
@State private var letter = LiveRun(schoolLetter, in: world)

Button("Add its dates") { letter.start(Letter(text: text, photo: nil)) }
RunStatus(letter) { count in Text("Found \(count) dates") }   // Progress with a stop button, the question, the result.
    .task { letter.carryOn() }                                 // What was open when the app last closed.
```

`letter.phase` is there for a screen of your own (`.declined` after a no, `.failed(why)` after a mistake), with `letter.answer(.yes)`, `letter.stop()` and `letter.reset()`, which clears the result. `QuestionCard(question)`
lists exactly what the agent wants to do.

A finished run keeps what it was given. Delete old ones with `try await world.clearRuns(endedBefore: monthAgo)`. To never do the
same thing twice, such as for a letter that is chosen again, let a tool look up whether it was done, as the starter does. Look
for what the change came from (the letter and the sentence in it) and not for the model's words, which differ each time.

## Shortcuts, Spotlight, the Action button and Siri

`swift run agents intents ../App/AgentIntents.swift` writes an App Intent for each agent, and the phrases that start it.
It is ordinary code that calls one function:

```swift
func perform() async throws -> some IntentResult & ReturnsValue<Int> & ProvidesDialog {
    let count = try await runAgent(schoolLetter, Letter(text: text, photo: photo.map { Image($0) }), in: world)
    return .result(value: count, dialog: "Found \(count) dates")
}
```

- Changes are listed on the system's own card, and nothing is made before a yes.
- Progress shows while it works, and the person can stop it. Stopped or cut off, the run is saved. Starting the same thing
  again within a day carries it on, with what it had read before. If that can be out of date, such as numbers that the person edits,
  put what makes it different into the input, such as `revision: book.revision`, and fill that in yourself in the App Intent.
- Apple reads titles and phrases when the app is built: they have to be fixed text. `check` says so when an agent takes or
  gives something else than its intent.
- On a locked iPhone the person unlocks it first. An agent without private data can have `.alwaysAllowed`.
  Private files of your own need `.completeFileProtection` when you write them. Saved runs can be read from the first unlock on, as is usual on iOS.
- Agents that take text, numbers, dates, links, a choice, a picture, or a record of those can be written by `intents`.
  Others are left out with a comment. A list of pictures or a sound file needs an intent of your own.

## Siri chooses by itself (from iOS 27.3)

`swift run agents siri ../App/SiriTools.swift` makes every agent a tool that Siri picks by what a person says. One Siri tool hides
all App Shortcuts of an app from Siri, so it is all agents or none, and deleting the file goes back to phrases. `check` then
finds missing agents and missing descriptions, which are what Siri chooses by. `siri --requests` writes a UI test that talks to
the real Siri on a phone: it passes when 9 of 10 requests reach the right agent, and the agents only pretend meanwhile.
`swarm-cli new Letters --app --siri` has both. Apple lets this run in builds from Xcode and for internal testers, and not yet in
the App Store. It needs Xcode 27.3.

## Search the app's own content

```swift
public let searchNotes = Tool<String, [Found]>("search_notes", "Searches the person's notes.", does: .reads, sends: .nowhere)

let notes = Spotlight("notes")
try await notes.add(Found(id: "42", title: "Boiler", text: "Serviced in May by Kim"))   // When the app saves a note.
world.providing(searchNotes) { try await notes.search($0) }
```

Spotlight finds by words, on the device, and not yet by meaning, so tell the model to try other words. What you add also shows in the phone's own search.

`try await AppleEars.words(in: file)` writes down a recording, such as a voice memo, on the device.

## Check it on a real iPhone

Apple's model, the calendar and Shortcuts behave differently on a phone than in the simulator. `App/Checks.swift` has checks
that run when the app is started with `--check`, and write `swarm-check.json`. `AGENTS.md` has the commands to start them
and to read the file. `"finished": false` means that the app died in the check after the last one listed.
