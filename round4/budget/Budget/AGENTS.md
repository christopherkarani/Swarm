# Budget

An iPhone app whose agent is written with Swarm. **Read `/home/user/pt/r4/swarm/USING_SWARM.md` before you change the agent, then
`/home/user/pt/r4/swarm/docs/using/iphone.md`.** Each is one page. If a file isn't there yet, run `swift package resolve` in `Kit`.

- `Kit/Sources/BudgetKit`: the agents, their tools, the sums (`Money.swift`) and the book with its file (`Book.swift`). Import only `Swarm`, and keep app code out.
- `App/World.swift`: where the book and the runs are kept. `App/MainView.swift`: the screens.
- `App/AgentIntents.swift`: what Shortcuts, Spotlight and Siri see. A new agent: `swift run agents intents`, and take over its intent.
- Money is whole cents and never a `Double`. No model takes part in the review. A budget changes only through `set_budgets`, which asks.
- Only `budget_review` has an intent. By hand on a real iPhone: lock it, say "Start my budget review in Budget", and nothing may be said before it is unlocked.
- After every change, in `Kit`: `swift build`, then `swift run agents check`, then `swift test`.
- Build the app: `xcodebuild -project Budget.xcodeproj -scheme Budget -destination 'generic/platform=iOS Simulator' -skipMacroValidation build`
- On a real iPhone: build with `-destination 'platform=iOS,id=<udid>' -allowProvisioningUpdates DEVELOPMENT_TEAM=<team>`, install with
  `xcrun devicectl device install app --device <udid> <app>`, then start the checks in `App/Checks.swift` with
  `xcrun devicectl device process launch --console --device <udid> com.example.budget --check`. Read them with
  `xcrun devicectl device copy from --device <udid> --domain-type appDataContainer --domain-identifier com.example.budget --source Documents/swarm-check.json --destination check.json`.
- Siri starts an agent by its set phrases. To let it choose by itself from iOS 27.3: `/home/user/pt/r4/swarm/docs/using/iphone.md`.
- Every problem is printed with its line and what to write instead. Do that before trying something else.
