# Food and health log for the private Soma lab

This variant targets iOS 17+. Open the Food tab (Coach off), More -> Food (Coach on), or
"Log food" in the quick actions.
The existing package owns its SQLite file. The upstream store is read-only. Keep changes inside
this package and verify the hooks in EXTRAS_PATCHES.md on every upstream update.

- Health log records weight, notes, single-day illness, migraine and individual doses. Sync once
  with a compatible test server to get its active medicine and supplement list. A blank slot
  means the phone has no entry. Web-only records stay in Soma. Extra doses use their own UUID.
- Each edit advances the local version. The phone sends its original and caches the server's
  correction separately. Unsent changes survive restart. Invalid or conflicting rows must be
  reviewed. Retry and undo are covered by HealthLogTests. Never infer a dose from a plan.
- Photo estimates: the AI names the foods and guesses grams. `FoodMatcher` then lets it pick the same food from
  the person's own list or the bundled USDA table, and the numbers come from there. Without a sure match the
  AI's own numbers stay, marked "AI estimate".
- "Continue with ChatGPT" uses the person's own plan: `ChatGPT/` and `ChatGPTLogin.swift`, copied from NOOP Forge
  (Copyright 2026 DX23876, PolyForm Noncommercial 1.0.0). Only tested against made-up answers. An API key also works.
- A configured photo provider can receive a downscaled JPEG, meal time, time zone and hint.
  AI output remains an estimate until confirmed. Check grams and macros, optionally substitute
  the nutrition of a specific food from the existing lookup, or enter values manually. Discard
  uses soft deletion. It cannot revoke an upload or guarantee removal of the local photo.
- Share the optional strap estimate only when upstream enables its experimental display.
  This is a separate field from spo2Pct. Missing data should stay missing.
- The core tests also run on Linux; the screens need a Mac. A push to `lab/food` builds the app and runs
  `NOOPiOSUITests` with made-up meals (`--demo-food`).
- Run swift test from this directory on a Mac. Also build the iOS app for Simulator and exercise
  offline edits, updated product list, two doses, corrections, denied camera permission,
  restore and device migration before any release. A macOS package build alone skips iOS views.
  Use an isolated test configuration with no personal tokens. The existing app defaults to the
  home server when configured, so explicitly select a disposable server for tests.
