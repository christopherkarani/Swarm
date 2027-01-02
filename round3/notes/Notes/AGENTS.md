# Notes

An iPhone app whose agent is written with Swarm. **Read `/home/user/pt/r3/swarm/USING_SWARM.md` before you change the agent, then
`/home/user/pt/r3/swarm/docs/using/iphone.md`.** Each is one page. If a file isn't there yet, run `swift package resolve` in `Kit`.

- `Kit/Sources/NotesKit`: `Agents.swift` the agent, its memory and tools. `Notebook.swift` the notes and their search. `Remembered.swift`
  the World, correcting and deleting. `Assistant.swift` what the screens show. Import only `Swarm`, and keep app code out.
- `App/World.swift`: the files and Apple's model. `App/MainView.swift`, `ChatView.swift`, `RememberedView.swift`: the screens.
- Everything stays on the device: `notesWorld` refuses any other model. Deleting a preference leaves no trace of its words: the tests search every file.
- After every change, in `Kit`: `swift build`, then `swift run agents check`, then `swift test`.
- Build the app: `xcodebuild -project Notes.xcodeproj -scheme Notes -destination 'generic/platform=iOS Simulator' -skipMacroValidation build`
- On a real iPhone: build with `-destination 'platform=iOS,id=<udid>' -allowProvisioningUpdates DEVELOPMENT_TEAM=<team>`, install with
  `xcrun devicectl device install app --device <udid> <app>`, then start the checks in `App/Checks.swift` with
  `xcrun devicectl device process launch --console --device <udid> com.example.notes --check`. Read them with
  `xcrun devicectl device copy from --device <udid> --domain-type appDataContainer --domain-identifier com.example.notes --source Documents/swarm-check.json --destination check.json`.
- Every problem is printed with its line and what to write instead. Do that before trying something else.
