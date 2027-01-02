# Letters

An iPhone app whose agent is written with Swarm. **Read `/home/user/pt/r5/swarm/USING_SWARM.md` before you change the agent, then
`/home/user/pt/r5/swarm/docs/using/iphone.md`.** Each is one page. If a file isn't there yet, run `swift package resolve` in `Kit`.

- `Kit/Sources/LettersKit`: the agent and its tools. Import only `Swarm` and `Foundation`, and keep app code out.
  `Finder.swift` finds days and times (code, not the model, and English only), `Plan.swift` makes events and recognizes those already there.
- `App/LetterPhoto.swift`: turns a photo into words before the agent starts. `App/PageScanner.swift`: the camera.
- The model only names what happens on a day that was found. Don't let it supply a day or a time.
- `App/World.swift`: the code behind each tool, such as the calendar. `App/MainView.swift`: the screen.
- `App/AgentIntents.swift`: what Shortcuts, Spotlight and Siri see. A new agent: `swift run agents intents`, and take over its intent.
- After every change, in `Kit`: `swift build`, then `swift run agents check`, then `swift test`.
- Build the app: `xcodebuild -project Letters.xcodeproj -scheme Letters -destination 'generic/platform=iOS Simulator' -skipMacroValidation build`
- On a real iPhone: build with `-destination 'platform=iOS,id=<udid>' -allowProvisioningUpdates DEVELOPMENT_TEAM=<team>`, install with
  `xcrun devicectl device install app --device <udid> <app>`, then start the checks in `App/Checks.swift` with
  `xcrun devicectl device process launch --console --device <udid> com.example.letters --check`. Read them with
  `xcrun devicectl device copy from --device <udid> --domain-type appDataContainer --domain-identifier com.example.letters --source Documents/swarm-check.json --destination check.json`.
- Siri starts an agent by its set phrases. To let it choose by itself from iOS 27.3: `/home/user/pt/r5/swarm/docs/using/iphone.md`.
- An app that opens files from other apps needs `LSSupportsOpeningDocumentsInPlace` set to `YES`, or it doesn't build for the Mac.
- Every problem is printed with its line and what to write instead. Do that before trying something else.
