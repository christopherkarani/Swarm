# Memos

An iPhone app whose agent is written with Swarm. **Read `/home/user/pt/r5/swarm/USING_SWARM.md` before you change the agent, then
`/home/user/pt/r5/swarm/docs/using/iphone.md`.** Each is one page. If a file isn't there yet, run `swift package resolve` in `Kit`.

- `Kit/Sources/MemosKit`: everything that runs without a phone. `Agents.swift` is the agent, `Todos.swift` checks what the model found,
  `When.swift` turns "tomorrow at nine" into a date, `Reminding.swift` adds each memo once, `Library.swift` keeps the sound files.
- `App/World.swift`: Apple's model, speech and Reminders. `App/Keeping.swift` and `App/Recorder.swift`: memos. `App/MainView.swift`: the screen.
- `App/AgentIntents.swift`: the Shortcut. Written by hand, because it takes a sound file. After the agent's input or result changes, take over the
  `// agent:` line that `swift run agents intents` prints.
- `Memos-Info.plist`: what Xcode can't generate. It stays outside `App`, or it would be copied into the app twice.
- After every change, in `Kit`: `swift build`, then `swift run agents check`, then `swift test`.
- Build the app: `xcodebuild -project Memos.xcodeproj -scheme Memos -destination 'generic/platform=iOS Simulator' -skipMacroValidation build`
- On a real iPhone: build with `-destination 'platform=iOS,id=<udid>' -allowProvisioningUpdates DEVELOPMENT_TEAM=<team>`, install with
  `xcrun devicectl device install app --device <udid> <app>`, then start the checks in `App/Checks.swift` with
  `xcrun devicectl device process launch --console --device <udid> com.example.memos --check`. Read them with
  `xcrun devicectl device copy from --device <udid> --domain-type appDataContainer --domain-identifier com.example.memos --source Documents/swarm-check.json --destination check.json`.
- Siri starts an agent by its set phrases. To let it choose by itself from iOS 27.3: `/home/user/pt/r5/swarm/docs/using/iphone.md`.
- An app that opens files from other apps needs `LSSupportsOpeningDocumentsInPlace` set to `YES`, or it doesn't build for the Mac.
- Every problem is printed with its line and what to write instead. Do that before trying something else.
