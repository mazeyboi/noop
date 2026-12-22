# Fork patches to upstream files

This fork (`mazeyboi/noop`) adds its own code in places upstream never touches, so upstream
releases merge cleanly. This file lists **every upstream file the fork changes**, and why.
Keep it to 3 or fewer app files, each a small insertion.

| Upstream path | Change | Why |
|---|---|---|
| `.github/workflows/` | Upstream's workflows deleted; the fork owns this directory (and `.github/fork/`). Upstream edits here are discarded at merge time by `.github/fork/scripts/merge-upstream.sh`. | Upstream's release, AltStore, branch-pruning and i18n jobs make no sense in a fork, and GitHub's `GITHUB_TOKEN` may not push workflow edits. |

| `project.yml` | `NOOPExtras` local package; `NOOPExtrasUI` product as a `NOOPiOS` dependency; `NSCameraUsageDescription` in the NOOPiOS Info properties; the `NOOPiOSUITests` target and `NOOPiOSScreens` scheme. Each block marked `# fork:`. | Links our screens into the iOS app; the camera is needed for barcodes and meal photos; the target uses the app in a simulator and takes screenshots. |
| `StrandiOS/App/StrandiOSApp.swift` | `import NOOPExtrasUI`; `ExtrasApp.shared.start()` right after NOOP sets its notification delegate; `ExtrasApp.shared.appBecameActive()` in the `.active` branch; `HomeRoot(` instead of `RootTabView(` in `iOSRootView`. 4 lines. | Our screens come first. Dose reminders share the notification delegate and pass everything else on to NOOP. |

App files touched: **1** (`RootTabView.swift` is upstream's own again). New files of ours in the app:

- `StrandiOS/Home/HomeRoot.swift`: the bridge. Reads NOOP's data into `BodyDay`, opens NOOP's own sleep, workout, live heart rate and strap screens inside our tabs, and switches to classic NOOP (`RootTabView`) and back.
- `StrandiOS/Home/LogDoseIntent.swift`: "Log medicine" and "Log supplement" in Shortcuts.
- `NOOPiOSUITests/`: the flows, with made-up data.

Everything else lives in `Packages/NOOPExtras` and its own database file (`Application Support/NOOPExtras/extras.sqlite`).
NOOP's own database is only read.

To change how it looks, start in `Packages/NOOPExtras/Sources/NOOPExtrasUI`: `Theme.swift` (colours), `TodayPage.swift`,
`BodyPage.swift`, `SettingsPage.swift`. To see it with made-up data, launch with `--demo-seed --demo-food`
(add `--page body` or `--page settings`), or `--demo-empty` for a first run.

If a merge conflicts in one of these files, re-apply the insertion by hand: each is marked `fork:`.
