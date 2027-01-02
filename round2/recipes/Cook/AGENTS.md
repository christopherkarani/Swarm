# Cook

An iPhone app you talk to, with an agent written with Swarm. **Read `/home/user/pt/r2/swarm/USING_SWARM.md` before you change the agent, then
`/home/user/pt/r2/swarm/docs/using/chats.md`, `/home/user/pt/r2/swarm/docs/using/iphone.md` and `/home/user/pt/r2/swarm/docs/using/voice.md`.** Each is one page. If a file isn't there yet,
run `swift package resolve` in `Kit`.

- `Kit/Sources/CookKit`: the agent and everything that can be tested without a phone. Import only `Swarm`, and keep app code out.
  - `Understanding.swift` turns plain words into a `Wish` without a model. `Answering.swift` decides what happens and what is said.
  - The model only sorts what the plain words don't cover, and points at lines of the recipe. It never writes what is said. Keep it so.
  - `KitchenStore.swift` keeps recipes, places and timers in one file. `KitchenVoice.swift` is about interrupting and calling out timers.
- `App/World.swift`: the one World. `App/Cooking.swift`: the conversation for the screen. `App/MainView.swift`: the screens.
- After every change, in `Kit`: `swift build`, then `swift run agents check`, then `swift test`. The tests speak with a `VoiceStandIn`.
- Type to the agent: `swift run agents chat cook_along "next"`. Plain words need no key. Free questions need `ANTHROPIC_API_KEY`.
- Build the app: `xcodebuild -project Cook.xcodeproj -scheme Cook -destination 'generic/platform=iOS Simulator' -skipMacroValidation build`
- The microphone, echo and the time to the first sound can only be judged on a real iPhone. `/home/user/pt/r2/swarm/docs/using/iphone.md` says how to run the checks there.
- Every problem is printed with its line and what to write instead. Do that before trying something else.
