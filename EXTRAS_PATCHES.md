# Fork patches to upstream files

This fork (`mazeyboi/noop`) adds its own code in places upstream never touches, so upstream
releases merge cleanly. This file lists **every upstream file the fork changes**, and why.
Keep it to 3 or fewer app files, each a small insertion.

| Upstream path | Change | Why |
|---|---|---|
| `.github/workflows/` | Upstream's workflows deleted; the fork owns this directory (and `.github/fork/`). Upstream edits here are discarded at merge time by `.github/fork/scripts/merge-upstream.sh`. | Upstream's release, AltStore, branch-pruning and i18n jobs make no sense in a fork, and GitHub's `GITHUB_TOKEN` may not push workflow edits. |

| `project.yml` | `NOOPExtras` local package; `NOOPExtrasUI` product as a `NOOPiOS` dependency; `NSCameraUsageDescription` in the NOOPiOS Info properties; the `NOOPiOSUITests` target and `NOOPiOSScreens` scheme. Each block marked `# fork:`. | Links the food log into the iOS app; the camera is needed for barcodes and meal photos; the target uses the food log in a simulator and takes screenshots. |
| `StrandiOS/App/RootTabView.swift` | `FoodLogScreen` as a normal tab in Coach's slot when Coach is off, else as the first row of More -> Body (`MoreDestination.foodLog`); "Log food" as the first quick action (`QuickAction.food`, sheet height 344 -> 410); `import NOOPExtrasUI`. 9 lines. | The food log opens the same way as NOOP's own screens (iPhone fits five tabs). |
| `StrandiOS/App/StrandiOSApp.swift` | `import NOOPExtrasUI`; `ExtrasApp.shared.appBecameActive()` in the existing `.active` scenePhase branch. 2 lines. | Estimates waiting meal photos and syncs to the home server when the app comes to the foreground. |

App files touched: **3** (target met). New files of ours in the app: `StrandiOS/App/FoodLogScreen.swift` (our log in NOOP's page frame,
sky and liquid gauge, which a package can't import) and `NOOPiOSUITests/`. Everything else lives in `Packages/NOOPExtras` and its own
database file (`Application Support/NOOPExtras/extras.sqlite`). NOOP's own database is only read.

If a merge conflicts in one of these files, re-apply the insertion by hand: each is marked `fork:`.
