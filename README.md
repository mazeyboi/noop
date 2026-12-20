# NOOP (personal build)

My own build of [NOOP](https://github.com/ryanbr/noop), the offline WHOOP companion app, for one iPhone.
It is not a product and is not distributed. Personal, non-commercial use only.

## What it is

- **NOOP** reads the strap over Bluetooth and keeps everything on the phone.
- This build adds a small set of extras in `Packages/NOOPExtras` and sends the data home to **Soma**,
  my own archive on a home server.
- Food and medicine logging is moving out of this app into **Ingesta**, a separate iPhone app.

| App | What it does | Repo |
|---|---|---|
| NOOP (this repo) | Strap data on the phone | `noop-soma-lab` |
| Ingesta | Logging: food, medicine, migraine | `phone-log` |
| Soma | Website: everything in one place, corrections, long-term view | `soma` |

## What differs from upstream NOOP

- `Packages/NOOPExtras`: the extras, with their own tests.
- `EXTRAS_PATCHES.md`: every upstream file this build touches, and why.
- Everything else is upstream NOOP unchanged.

## How it gets on the phone

The app is built on GitHub Actions (macOS) and signed and installed by a small server at home
whenever the phone is on home Wi-Fi. No App Store, no Apple Health.

## Credit and licence

NOOP is made by NoopApp and its contributors, not by me. Their original README is kept in
[`docs/NOOP-README.md`](docs/NOOP-README.md).

Licensed under the PolyForm Noncommercial License 1.0.0, see [`LICENSE`](LICENSE),
[`NOTICE`](NOTICE) and [`ATTRIBUTION.md`](ATTRIBUTION.md). The changes in this build are under the
same licence.
