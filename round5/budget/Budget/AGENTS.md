# Budget

An iPhone app whose agent is written with Swarm. **Read `/home/user/pt/r5/swarm/USING_SWARM.md` before you change the agent, then
`/home/user/pt/r5/swarm/docs/using/iphone.md`.** Each is one page. If a file isn't there yet, run `swift package resolve` in `Kit`.

- `Kit/Sources/BudgetKit`: the agent and its tools. Import only `Swarm`, and keep app code out.
- `Kit/Sources/BudgetKit/Wiring.swift`: the code behind each tool, which the tests use too. `App/World.swift`: the phone's files and model.
- `App/AgentIntents.swift`: what Shortcuts, Spotlight, the Action button and Siri see. `App/MainView.swift`, `ReviewViews.swift`, `Editors.swift`: the screens.
- After every change, in `Kit`: `swift build`, then `swift run agents check`, then `swift test`.
- Build the app: `xcodebuild -project Budget.xcodeproj -scheme Budget -destination 'generic/platform=iOS Simulator' -skipMacroValidation build`
- On a real iPhone: build with `-destination 'platform=iOS,id=<udid>' -allowProvisioningUpdates DEVELOPMENT_TEAM=<team>`, install with
  `xcrun devicectl device install app --device <udid> <app>`, then start the checks in `App/Checks.swift` with
  `xcrun devicectl device process launch --console --device <udid> com.example.budget --check`. Read them with
  `xcrun devicectl device copy from --device <udid> --domain-type appDataContainer --domain-identifier com.example.budget --source Documents/swarm-check.json --destination check.json`.
- Siri starts an agent by its set phrases. To let it choose by itself from iOS 27.3: `/home/user/pt/r5/swarm/docs/using/iphone.md`.
- An app that opens files from other apps needs `LSSupportsOpeningDocumentsInPlace` set to `YES`, or it doesn't build for the Mac.
- Every problem is printed with its line and what to write instead. Do that before trying something else.
