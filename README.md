# Swarm

Agents in Swift that you can read, check and run anywhere: in an iPhone app, on a Mac or on a Linux server.

> This is the `rewrite` branch. It has nothing in common with 0.7, which is on `main`, and its API will change.
> See [CHANGELOG.md](CHANGELOG.md) for what is here and what isn't yet.

```swift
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

This is ordinary Swift, checked by the compiler, and then kept as data. That is what makes the rest possible:

- **It stops before it changes anything** and shows every change it is about to make, in one list. After a yes it
  makes exactly those.
- **It survives.** Every step is saved. If the app or server dies, the run carries on where it was, on any machine,
  and a change is never made twice. If nobody can know whether a change was made, it asks.
- **You know what it can do before it runs**: what it changes, what it reads, and what leaves the device. Results
  marked private can't reach a cloud model.
- **It runs anywhere.** An agent names tools and kinds of model. Each app or server supplies its own.
- **It can be explained and replayed.** `why` shows only what led to a change. `replay` runs your edited agent
  against yesterday's run.
- **Coding agents can write it.** One page to read, one `check` command, and compiler errors that say what to
  write instead.

## Start

```sh
git clone -b rewrite https://github.com/christopherkarani/Swarm && cd Swarm
swift run swarm-cli new MyAgents
swift run swarm-cli new Shop --bot telegram     # a bot for a Linux server. Or whatsapp, with phone calls
swift run swarm-cli new Letters --app           # an iPhone app with Shortcuts. Add --voice to talk to it
cd MyAgents && swift run agents check && swift test
```

Then read [USING_SWARM.md](USING_SWARM.md). It is one page, for people and for coding agents.
[Examples/SchoolLetter](Examples/SchoolLetter) runs the agent above on Linux with Claude and Postgres.

| Library | For |
|---|---|
| `Swarm` | Writing and running agents. Needs only Foundation |
| `SwarmBots` | Telegram, WhatsApp and phone calls on a server |
| `SwarmApple` | Apple's model on the device, Shortcuts, Spotlight and SwiftUI |
| `SwarmTesting` | Tests with scripted models and recorded tools |
| `SwarmServer` | Several servers sharing runs through Postgres, and clean shutdown |
| `SwarmCommands` | `check`, `run`, `why`, `replay` and an MCP server for your agents |

It is tested with Swift 6.4 on Linux and macOS 27. On Apple platforms it needs iOS 27 or macOS 27.

## License

MIT. See [LICENSE](LICENSE).
