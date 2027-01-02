# Recipes

An iPhone app you talk to, with an agent written with Swarm. **Read `/home/user/pt/r5/swarm/USING_SWARM.md` before you change the agent, then
`/home/user/pt/r5/swarm/docs/using/chats.md`, `/home/user/pt/r5/swarm/docs/using/iphone.md` and `/home/user/pt/r5/swarm/docs/using/voice.md`.** Each is one page. If a file isn't there yet,
run `swift package resolve` in `Kit`.

- `Kit/Sources/RecipesKit`: everything that runs without Apple's frameworks. `Recipe` cuts pasted text, `Orders` understands commands
  without a model, `Kitchen` keeps recipes, places and timers, `Hearing` is between the microphone and `VoiceChat`, and `Agents` is the agent.
- Amounts are only ever read from the recipe's own lines. The model may point at lines, and never writes an answer.
- What the voice says by itself must never be a command: `itsOwnWordsArentCommands` tests it. Add new sentences there.
- `App/World.swift`: the one World and notifications. `App/Cooking.swift`: the conversation. `App/CookView.swift` and `App/MainView.swift`: the screens.
- After every change, in `Kit`: `swift build`, then `swift run agents check`, then `swift test`. The tests speak with a `VoiceStandIn`.
- Type to the agent: `RECIPE="$(cat recipe.txt)" swift run agents chat cook_helper "next"`. No cloud model is used.
- Build the app: `xcodebuild -project Recipes.xcodeproj -scheme Recipes -destination 'generic/platform=iOS Simulator' -skipMacroValidation build`
- The microphone, echo and the time to the first sound can only be judged on a real iPhone. `/home/user/pt/r5/swarm/docs/using/iphone.md` says how to run the checks there.
- Every problem is printed with its line and what to write instead. Do that before trying something else.
