# NOOPExtras

The start screen and everything you log by hand: food, weight, medicine, supplements, symptoms and notes.
It keeps its own database (`Application Support/NOOPExtras/extras.sqlite`), works offline, and sends to Soma when it can.
NOOP's database is only read.

## Where to change things

| You want to change | Open |
|---|---|
| Colours | `Sources/NOOPExtrasUI/Theme.swift` |
| Today, Body, Settings | `TodayPage.swift`, `BodyPage.swift`, `SettingsPage.swift` |
| Adding food | `AddFood.swift`, camera in `FoodCamera.swift`, barcode result in `BarcodeSheet.swift` |
| Which plain foods come first | `Sources/NOOPExtras/Resources/common_foods.txt` (one line per food) |

## Food numbers

- **Plain foods**: the Danish Frida table (DTU, CC-BY 4.0) and USDA, both inside the app. `common_foods.txt` picks the
  everyday ones, gives them a short name and a normal portion.
- **Barcodes and packaged products**: Open Food Facts. A barcode is looked up when you scan it. A name is only sent when
  you press "Search packaged products online".
- **Photos**: ChatGPT names the foods and guesses the grams, `FoodMatcher` takes the numbers from the tables above when it
  is sure. Nothing counts until you confirm it.
- `Tools/build_frida_foods.py` and `Tools/build_generic_foods.py` rebuild the two tables.

## Rules

- Medicine and supplements are two kinds everywhere: own list, own reminders, own shortcut.
- Soma owns both lists. The phone never guesses a dose; a blank means nothing was logged.
- The phone keeps your original and Soma's correction apart.

## Test

`swift test` here. The flows are in `NOOPiOSUITests` (scheme `NOOPiOSScreens`), with made-up data.
The ChatGPT sign-in is copied from NOOP Forge (Copyright 2026 DX23876, PolyForm Noncommercial 1.0.0).
