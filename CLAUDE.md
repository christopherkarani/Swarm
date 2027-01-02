# CLAUDE.md

For coding agents that change Swarm itself. To build an app with Swarm, read [USING_SWARM.md](USING_SWARM.md).
The rules in [AGENTS.md](AGENTS.md) apply too.

## How it works

`#Agent` lets the compiler check its closure as ordinary Swift. The macro then rewrites it to a `Blueprint`: steps
and expressions that are plain Codable data. A `SavedRun` is a blueprint, an input and a list of events. One pure
function, `next(run, rules)`, walks the steps, takes results from the events, and says what to do now. `Driver` is
the only code with effects: it does that work, saves the events, and asks `next` again.

```
Sources/
  SwarmMacros/       #Agent and @Generable. StepCompiler turns Swift syntax into steps
  Swarm/Values/      Value, Shape, @Generable, fingerprints
  Swarm/Language/    Function (ordinary functions as steps), Tool, Step, Expr, Blueprint, Agent, and the words ask, pursue, collect, improve, attempt, require
  Swarm/Runs/        Events, next(), history for `why`, replay. Pure: no clock, no files, no network
  Swarm/Hosts/       World, Driver, stores, chats, limits, check, stopping
  Swarm/Models/      Claude and OpenAI-compatible services, over plain HTTP
  SwarmApple/        Apple's on-device model, App Intents, SwiftUI, Spotlight. Empty on Linux. Test the real one with SWARM_TEST_APPLE=1
  SwarmBots/         Telegram, WhatsApp and phone calls: receiving, buttons, delivering. Messenger is what another service has to do
  SwarmTesting/  SwarmServer/  SwarmCommands/  SwarmCLI/
Tests/Mistakes/      Right and wrong code, with what the compiler has to say about it
```

## Rules that must stay true

- `next` is pure, and the same events always give the same answer. Test it without a model or a store.
- A chat is a list of lines and a run for each answer. A line's id makes saving it twice harmless, so a turn can be
  cut off anywhere. Whoever finds it does the same steps again.
- `began` is saved before a change is made. A change that was cut off is looked up or asked about, never repeated.
- A yes covers the listed changes with those exact inputs. Anything else asks again.
- A run keeps the blueprint it started with. Saved blueprints and events have to stay readable, so add to them
  and don't rename.
- A value's limit follows it through every expression, and through the conditions that led to it. `check` and the
  running agent both enforce it.
- Anything the macro can't express is an error on that line that says what to write instead. Never drop code silently.
- `Swarm` imports only Foundation.

## Working on it

```sh
swift build --build-tests && swift test --skip-build
scripts/ci/check-mistakes.sh            # after a change to a macro or to its messages. Takes a name to check a few
SWARM_TEST_POSTGRES=1 swift test --filter PostgresTests    # Postgres on localhost, user, password, database `swarm`
scripts/ci/check-chats.sh 30              # chats with processes killed at random. Needs Postgres and python3
scripts/ci/check-bot.sh 20                # the bot that swarm-cli writes, killed at random. Also with --whatsapp first. Needs Postgres and python3
scripts/ci/check-app.sh                   # the iPhone app that swarm-cli writes. On a Mac it is also built for iOS
scripts/ci/check-server-example.sh      # real processes, Postgres, a kill -9 and a SIGTERM
```

- Public types are `Sendable` and have a doc comment. No `@unchecked Sendable` without a comment that says why.
- New syntax in `#Agent` needs an `accept-` file and a `stop-` file in `Tests/Mistakes`, and a line in USING_SWARM.md.
- USING_SWARM.md stays one page, and so does each page in `docs/using/`. Record what users notice under `Unreleased` in CHANGELOG.md.
- Never push to `main`. Don't commit `Package.resolved`.
- Issues are GitHub Issues on `christopherkarani/Swarm`: see `docs/agents/`.
