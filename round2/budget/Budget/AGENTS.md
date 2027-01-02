# Budget

An iPhone app whose agent is written with Swarm. **Read `/home/user/pt/r2/swarm/USING_SWARM.md` before you change the agent, then
`/home/user/pt/r2/swarm/docs/using/iphone.md`.** Each is one page. If a file isn't there yet, run `swift package resolve` in `Kit`.

- `Kit/Sources/BudgetKit`: everything that can be tested without a phone. `Agents.swift` has the agents and tools, `Review.swift` every sum and the
  words Siri says, `Money.swift` reading and writing amounts, `Import.swift` bank files, `Keeper.swift` the file and the code behind the tools.
- `App`: the World with Apple's model, the screen, and `AgentIntents.swift` for Siri, Shortcuts and the Action button. A new agent needs an intent there.
- Amounts are whole cents. No model ever gets one or works one out: `sort_spending` is the only agent with a model, and sees names.
- Every change to the budget goes through `change_budget`, which asks. `add_spending` is allowed without a question, as the person just said it.
- Nothing leaves the phone: no cloud model, no backup, no `ReturnsValue`, files protected while it is locked. Intents need the iPhone itself unlocked.
- After every change, in `Kit`: `swift build`, then `swift run agents check`, then `swift test`.
- Build the app: `xcodebuild -project Budget.xcodeproj -scheme Budget -destination 'generic/platform=iOS Simulator' -skipMacroValidation build`
- On a real iPhone: build with `-destination 'platform=iOS,id=<udid>' -allowProvisioningUpdates DEVELOPMENT_TEAM=<team>`, install with
  `xcrun devicectl device install app --device <udid> <app>`, then start the checks in `App/Checks.swift` with
  `xcrun devicectl device process launch --console --device <udid> com.example.budget --check`. Read them with
  `xcrun devicectl device copy from --device <udid> --domain-type appDataContainer --domain-identifier com.example.budget --source Documents/swarm-check.json --destination check.json`.
- Siri starts an agent by its set phrases. Don't add `SiriTools.swift` while anyone is below iOS 27.3: it hides the phrases from Siri.
- Every problem is printed with its line and what to write instead. Do that before trying something else.
