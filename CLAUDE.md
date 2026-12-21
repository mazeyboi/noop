# CLAUDE.md

Personal iOS build of NOOP with extras that sync data to Soma.

- Put personal changes in `Packages/NOOPExtras` whenever possible.
- If an upstream file must be modified, document it in `EXTRAS_PATCHES.md`.
- CI builds the unsigned IPA via `.github/workflows/lab-ios-build.yml` (branches: `lab/noop-profile`, `lab/food`, `lab/food-ipa`).
- Do **not** auto-load the full upstream `AGENTS.md` (~27 KB) for normal work. Only consult specific sections of `AGENTS.md` or `docs/` if modifying upstream BLE/protocol/core code or preparing an upstream PR.