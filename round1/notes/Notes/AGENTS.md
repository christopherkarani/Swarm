# Notes

An iPhone notes app with an assistant written with Swarm. It finds things in the notes and remembers how the person likes
things. **Read `USING_SWARM.md` in the Swarm copy (`../../swarm` from here) before you change the agent, then `docs/using/chats.md`,
`memory.md` and `iphone.md` there.** Each is one page. That copy has to lie beside the `notes` folder, also on the Mac.

- `Kit/Sources/NotesKit/Agents.swift`: the agent, its two tools and its memory.
- `Kit/Sources/NotesKit/Assistant.swift`: the one World, and the chat as the screen shows it. `Notes.swift` and `NoteSearch.swift`: the notes.
- `App/World.swift`: Apple's model and where things are saved. The other files in `App` are screens. Put what can be tested in `Kit`.
- To use it in a notes app that exists already, replace what `found` and `read` in `Notes.swift` read from.
- After every change, in `Kit`: `swift build`, then `swift run agents check`, then `swift test`.
- Build the app: `xcodebuild -project Notes.xcodeproj -scheme Notes -destination 'generic/platform=iOS Simulator' -skipMacroValidation build`
- On a real iPhone: build with `-destination 'platform=iOS,id=<udid>' -allowProvisioningUpdates DEVELOPMENT_TEAM=<team>`, install with
  `xcrun devicectl device install app --device <udid> <app>`, then start the checks in `App/Checks.swift` with
  `xcrun devicectl device process launch --console --device <udid> com.example.notes --check`. Read them with
  `xcrun devicectl device copy from --device <udid> --domain-type appDataContainer --domain-identifier com.example.notes --source Documents/swarm-check.json --destination check.json`.

## Everything stays on the phone

- The model is Apple's on-device one. The tools have `resultMayReach: .nowhere` and the World `mayReach: .nowhere`, so a cloud model
  is refused before the first message. A test holds on to this.
- The notes, chats and memory are left out of backups (`App/World.swift`), so they are lost with the phone.
- There is no Siri, Shortcut or Spotlight on purpose: what goes through them leaves the app.

## Known

- Keep the app's store a `FileStore`. In this copy of Swarm, forgetting a learned fact crashes a `MemoryStore`.
