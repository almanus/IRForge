# IRForge

An iPhone IR remote app for the Ocrustar USB-C IR dongle (audio-driven on iOS).

> **Status: work in progress.** The app was written on Windows and has **not been compiled on a Mac or run on a
> phone yet**, and a few screens are still missing (see [HANDOFF.md](HANDOFF.md)). There is no download to install
> yet. If you want to help, build it with the steps under *Building* below.

**You need:** an iPhone with USB-C (iOS 17+), an Ocrustar USB-C IR dongle, and an Apple ID to sideload the app
(a free one works, but the install expires after 7 days).

## What it does

- **Model lookup**: type a brand and/or model (or scan the label with the camera). Fuzzy matching ignores screen size and region suffixes (`55UN7300AUD` finds `65UN7300PUF`), and remote model numbers (`BN59-…`, `AKB…`) work too.
- **Halving search**: sends half the candidate codes, you answer *yes / something else / nothing*, repeat. About 8 questions for every TV code in the database. If you pick a brand, its codes are weighted heavily so they are isolated first.
- **Brute force**: fires codes back to back, most common first. When you tap *It reacted!*, the app takes the codes from the last 2.5 s and narrows them down with a short halving search, so your reaction time doesn't matter.
- **Full remote from one code**: once a code works, every remote in the database that shares it (same protocol + address) votes on the rest of the buttons.
- **Power sweep**: sends every power code for a device type.
- **Remotes**: physical-style layout, hold-to-repeat, haptics, a signal viewer, rename/delete buttons, and import/export of Flipper Zero `.ir` files.
- **Calibration**: tries each waveform preset on a known code, so you can see which one your dongle needs.

## How sending works

iOS cannot talk to raw USB devices, so the dongle is driven as a USB audio device. Each IR mark is played as a tone at **half** the carrier (19 kHz for 38 kHz) in stereo antiphase. With anti-parallel LEDs between L and R this flashes at the full carrier. Volume must be at maximum. Other presets (same phase, left only, 96 kHz full carrier) are in Settings ▸ Calibrate.

**Quick hardware check before installing anything:** run `python tools/make_test_wavs.py`, copy a WAV from `test-wavs/` to the iPhone, plug the dongle in, set the volume to max and play it from the Files app pointed at the TV.

## Code database

`tools/build_db.py` builds `App/Resources/codes.sqlite`:
- [Flipper-IRDB](https://github.com/Lucaslhm/Flipper-IRDB) (CC0). Its `_Converted_/CSV` folder is skipped because that conversion drops the inverted command byte (Samsung power becomes `02 00` instead of `02 FD`), so those codes never work. ACs are skipped.
- Optional: [probonopd/irdb](https://github.com/probonopd/irdb), converted here with correct protocol rules. Its license requires showing its attribution notice (the app does this automatically) and **opening an issue on that repo before using it**. Enable it with the `include_irdb` workflow input or a repo variable `INCLUDE_IRDB=true`.

Every signal is encoded to timings by `tools/irproto.py` and de-duplicated by decoded content. That gives ≈55k unique signals across 5.5k remotes (≈70k / 8.8k with irdb). `Tests/IRForgeTests/golden.json` keeps the Swift encoder (used for `.ir` imports) identical to the Python one.

## Building (no Mac needed)

1. Fork or clone this repo on GitHub.
2. Open the **Actions** tab, pick **Build IPA** and press **Run workflow**. It runs on a macOS runner: it builds the database, generates the Xcode project with XcodeGen, runs the unit tests, and uploads an unsigned `IRForge.ipa` artifact.
3. Download the artifact and sign + install it with [Sideloadly](https://sideloadly.io) using your Apple ID.

With a Mac you can instead run `./scripts/mac_build.sh` (see [HANDOFF.md](HANDOFF.md)).

Locally (Python only): `python tools/test_irproto.py`, `python tools/build_db.py --flipper <path> --out App/Resources/codes.sqlite`.
