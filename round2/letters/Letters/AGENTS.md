# Letters

An iPhone app whose agent is written with Swarm. **Read `/home/user/pt/r2/swarm/USING_SWARM.md` before you change the agent, then
`/home/user/pt/r2/swarm/docs/using/iphone.md`.** Each is one page. If a file isn't there yet, run `swift package resolve` in `Kit`.

- `Kit/Sources/LettersKit`: the agent and its tools. Import only `Swarm`, and keep app code out.
  `Dates.swift` checks what the model read, and `DateBook.swift` keeps dates from being added twice.
- `App/World.swift`: the phone's calendar and where runs are saved. `App/MainView.swift`: the screen. `App/LetterReader.swift`:
  the words in photos and PDFs, read on the phone. Letters must never leave it.
- `App/AgentIntents.swift`: what Shortcuts, Spotlight and Siri see. A new agent: `swift run agents intents`, and take over its intent. Keep its `Pages`, which were added by hand.
- After every change, in `Kit`: `swift build`, then `swift run agents check`, then `swift test`.
- Build the app: `xcodebuild -project Letters.xcodeproj -scheme Letters -destination 'generic/platform=iOS Simulator' -skipMacroValidation build`
- On a real iPhone: build with `-destination 'platform=iOS,id=<udid>' -allowProvisioningUpdates DEVELOPMENT_TEAM=<team>`, install with
  `xcrun devicectl device install app --device <udid> <app>`, then start the checks in `App/Checks.swift` with
  `xcrun devicectl device process launch --console --device <udid> com.example.letters --check`. Read them with
  `xcrun devicectl device copy from --device <udid> --domain-type appDataContainer --domain-identifier com.example.letters --source Documents/swarm-check.json --destination check.json`.
- Siri starts an agent by its set phrases. To let it choose by itself from iOS 27.3: `/home/user/pt/r2/swarm/docs/using/iphone.md`.
- Every problem is printed with its line and what to write instead. Do that before trying something else.
