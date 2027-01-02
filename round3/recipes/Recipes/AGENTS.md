# Recipes

An iPhone app you talk to, with an agent written with Swarm. **Read `/home/user/pt/r3/swarm/USING_SWARM.md` before you change the agent, then
`/home/user/pt/r3/swarm/docs/using/chats.md`, `/home/user/pt/r3/swarm/docs/using/iphone.md` and `/home/user/pt/r3/swarm/docs/using/voice.md`.** Each is one page. If a file isn't there yet,
run `swift package resolve` in `Kit`.

- `Kit/Sources/RecipesKit`: everything that can be tested without a phone. Import only `Swarm` there.
  - `Understand.swift` turns what was said into a command. No model is involved, so a command always works.
  - `Agents.swift` is the agent, `Kitchen.swift` the saved recipes, places and timers, `Answers.swift` all that is said.
  - `Listening.swift` lets commands through while the phone speaks. Nothing the app says may itself be a command: add new sentences to `saysNothingThatIsACommand`.
- Amounts are only ever quoted. A model may point at lines of the recipe, and never writes what is said.
- `App`: the screens, notifications and the sound.
- After every change, in `Kit`: `swift build`, then `swift run agents check`, then `swift test`. The tests speak with a `VoiceStandIn`.
- Type to the agent: `swift run agents chat cook "next" --chat mine`. Without Apple's model, free questions get no answer.
- Build the app: `xcodebuild -project Recipes.xcodeproj -scheme Recipes -destination 'generic/platform=iOS Simulator' -skipMacroValidation build`
- The microphone, echo and the time to the first sound can only be judged on a real iPhone. `/home/user/pt/r3/swarm/docs/using/iphone.md` says how to run the checks there.
- Every problem is printed with its line and what to write instead. Do that before trying something else.
