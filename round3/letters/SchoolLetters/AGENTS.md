# SchoolLetters

An iPhone app whose agent is written with Swarm. **Read `/home/user/pt/r3/swarm/USING_SWARM.md` before you change the agent, then
`/home/user/pt/r3/swarm/docs/using/iphone.md`.** Each is one page. If a file isn't there yet, run `swift package resolve` in `Kit`.

- `Kit/Sources/SchoolLettersKit`: the agent and its tools. Import only `Swarm`, and keep app code out.
  - `Agents.swift`: the steps. The model only names events and copies dates. `LetterText.swift` finds the dates, years and times in the
    letter, and `Steps.swift` offers only what is found there. Day, weekday and year never come from the model.
  - `Calendar.swift`: when two events are the same, and `World.letters`, which the app, its checks and the tests share.
- `App/World.swift`: the phone's calendar, and reading a photo. `App/MainView.swift`: the screen.
- `App/AgentIntents.swift`: what Shortcuts, Spotlight and Siri see. A new agent: `swift run agents intents`, and take over its intent.
- After every change, in `Kit`: `swift build`, then `swift run agents check`, then `swift test`.
- Build the app: `xcodebuild -project SchoolLetters.xcodeproj -scheme SchoolLetters -destination 'generic/platform=iOS Simulator' -skipMacroValidation build`
- On a real iPhone: build with `-destination 'platform=iOS,id=<udid>' -allowProvisioningUpdates DEVELOPMENT_TEAM=<team>`, install with
  `xcrun devicectl device install app --device <udid> <app>`, then start the checks in `App/Checks.swift` with
  `xcrun devicectl device process launch --console --device <udid> com.example.schoolletters --check`. Read them with
  `xcrun devicectl device copy from --device <udid> --domain-type appDataContainer --domain-identifier com.example.schoolletters --source Documents/swarm-check.json --destination check.json`.
- Siri starts an agent by its set phrases. To let it choose by itself from iOS 27.3: `/home/user/pt/r3/swarm/docs/using/iphone.md`.
- Every problem is printed with its line and what to write instead. Do that before trying something else.
