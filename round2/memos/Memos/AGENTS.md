# Memos

An iPhone app whose agent is written with Swarm. **Read `/home/user/pt/r2/swarm/USING_SWARM.md` before you change the agent, then
`/home/user/pt/r2/swarm/docs/using/iphone.md`.** Each is one page. If a file isn't there yet, run `swift package resolve` in `Kit`.

- `Kit/Sources/MemosKit`: `Agents.swift` has the agent and its tools, `Days.swift` the functions it calls, `MemoLibrary.swift` the saved
  recordings, and `Connecting.swift` the code behind the tools. Import only `Swarm`, and keep app code out.
- `App/Sound.swift`: recording and speech recognition. `App/Reminders.swift`: Reminders. `App/MainView.swift`: the screen.
- Words from a memo may go nowhere: `write_down` says so, and a World with a model in the cloud is refused.
- A memo is known by its sound, by its words on the same day, and by the mark on its reminders. So its tasks are made once.
- `App/AgentIntents.swift`: what Shortcuts, Spotlight and Siri see. A new agent: `swift run agents intents`, and take over its intent.
- After every change, in `Kit`: `swift build`, then `swift run agents check`, then `swift test`.
- Build the app: `xcodebuild -project Memos.xcodeproj -scheme Memos -destination 'generic/platform=iOS Simulator' -skipMacroValidation build`
- On a real iPhone: build with `-destination 'platform=iOS,id=<udid>' -allowProvisioningUpdates DEVELOPMENT_TEAM=<team>`, install with
  `xcrun devicectl device install app --device <udid> <app>`, then start the checks in `App/Checks.swift` with
  `xcrun devicectl device process launch --console --device <udid> com.example.memos --check`. Read them with
  `xcrun devicectl device copy from --device <udid> --domain-type appDataContainer --domain-identifier com.example.memos --source Documents/swarm-check.json --destination check.json`.
- Siri starts an agent by its set phrases. To let it choose by itself from iOS 27.3: `/home/user/pt/r2/swarm/docs/using/iphone.md`.
- Every problem is printed with its line and what to write instead. Do that before trying something else.
