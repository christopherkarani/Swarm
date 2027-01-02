# Memos

An iPhone app whose agent is written with Swarm. **Read `/home/user/pt/r4/swarm/USING_SWARM.md` before you change the agent, then
`/home/user/pt/r4/swarm/docs/using/iphone.md`.** Each is one page. If a file isn't there yet, run `swift package resolve` in `Kit`.

- `Kit/Sources/MemosKit`: the agent and its tools. Import only `Swarm`, and keep app code out.
  `Agents.swift` has the steps, `Tidy.swift` and `Due.swift` work out the list and each day in plain code, `Library.swift` keeps
  the recordings and what was added, and `MemoWorld.swift` joins them. The app and the tests use the same World.
- `App/World.swift`: Apple's model, speech recognition and Reminders. `App/MainView.swift`: the screen. `App/Recorder.swift`: the microphone.
- The model only copies what was said. Never let it work out a date. `Due.swift` knows English: other languages keep the words without a day.
- There are no Shortcuts yet: an intent that takes a sound file has to be written by hand.
- After every change, in `Kit`: `swift build`, then `swift run agents check`, then `swift test`.
- Build the app: `xcodebuild -project Memos.xcodeproj -scheme Memos -destination 'generic/platform=iOS Simulator' -skipMacroValidation build`
- On a real iPhone: build with `-destination 'platform=iOS,id=<udid>' -allowProvisioningUpdates DEVELOPMENT_TEAM=<team>`, install with
  `xcrun devicectl device install app --device <udid> <app>`, then start the checks in `App/Checks.swift` with
  `xcrun devicectl device process launch --console --device <udid> com.example.memos --check`. Read them with
  `xcrun devicectl device copy from --device <udid> --domain-type appDataContainer --domain-identifier com.example.memos --source Documents/swarm-check.json --destination check.json`.
- Every problem is printed with its line and what to write instead. Do that before trying something else.
