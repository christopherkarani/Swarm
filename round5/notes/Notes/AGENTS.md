# Notes

A notes app for the iPhone with an assistant written with Swarm. It searches the notes and remembers how the person likes things. **Read `/home/user/pt/r5/swarm/USING_SWARM.md` before you change the agent, then
`/home/user/pt/r5/swarm/docs/using/iphone.md`.** Each is one page. If a file isn't there yet, run `swift package resolve` in `Kit`.

- `/home/user/pt/r5/swarm/docs/using/memory.md` and `chats.md` explain the memory and the chat.
- `Kit/Sources/NotesKit`: everything that runs without Apple's frameworks. `Helper.swift` has the agent, its tools and its memory,
  `NoteBook.swift` the notes and the search, `Assistant.swift` the World and deleting, `ChatScreen.swift` what the views show.
- `App`: only views, and `World.swift` with the folder and Apple's model.
- Rules: no model that isn't on the device. Nothing from a note may become a remembered wish. Deleting leaves nothing in the
  assistant's folder, and the app says so where it can't promise that. There is no App Intent, because its runs aren't part of the chat.
- `swift run agents chat notes_helper "…"` uses Apple's model on a Mac, and a local one on `localhost:11434` elsewhere.
- After every change, in `Kit`: `swift build`, then `swift run agents check`, then `swift test`.
- Build the app: `xcodebuild -project Notes.xcodeproj -scheme Notes -destination 'generic/platform=iOS Simulator' -skipMacroValidation build`
- On a real iPhone: build with `-destination 'platform=iOS,id=<udid>' -allowProvisioningUpdates DEVELOPMENT_TEAM=<team>`, install with
  `xcrun devicectl device install app --device <udid> <app>`, then start the checks in `App/Checks.swift` with
  `xcrun devicectl device process launch --console --device <udid> com.example.notes --check`. Read them with
  `xcrun devicectl device copy from --device <udid> --domain-type appDataContainer --domain-identifier com.example.notes --source Documents/swarm-check.json --destination check.json`.
- Every problem is printed with its line and what to write instead. Do that before trying something else.
