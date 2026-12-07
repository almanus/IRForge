# Handoff: finish and install IRForge (for Claude Code on the Mac)

You're picking up an iOS app that was written on Windows. **It has never been compiled.** Your job is
to get it building, finish the missing pieces listed below, and help the user install it on their iPhone.

## What it is
IRForge is an IR remote app for an iPhone with USB-C plus an Ocrustar USB-C IR dongle. On iOS the dongle
is a **USB audio device**: every IR mark is played as a tone at half the carrier frequency, in stereo
antiphase (`App/Audio/Waveform.swift`, `App/Audio/IRTransmitter.swift`). There is no raw USB access on iOS.

- SwiftUI app, iOS 17+. The project is generated with XcodeGen from `project.yml`; `IRForge.xcodeproj` is not committed.
- `tools/build_db.py` builds `App/Resources/codes.sqlite` from Flipper-IRDB. The build script does this.
  `tools/irproto.py` is the reference encoder; `Tests/IRForgeTests/golden.json` keeps the Swift encoder in sync.
- `tools/search_check.py` mirrors `App/Data/ModelSearch.swift` so search ranking can be checked against the
  real database: `python3 tools/search_check.py App/Resources/codes.sqlite "samsung tv" "KD-65X85J"`.

## Build commands
```bash
./scripts/mac_build.sh test     # builds the database, generates the project, compiles and runs unit tests on a simulator
./scripts/mac_build.sh          # same setup, then opens Xcode
DEVELOPMENT_TEAM=XXXXXXXXXX ./scripts/mac_build.sh ipa   # signed development IPA in build/
```
Requirements: Xcode (opened once), Homebrew (the script installs xcodegen), python3, git.

## Current state: what's missing
The engines and most screens exist. These views are referenced but **not defined yet**:

| Missing | Referenced from | Notes |
|---|---|---|
| `UniversalRemoteScreen(scope:)` | `App/UI/ContentView.swift` (`FindDestination`) | UI for `UniversalRemoteModel` (`App/Finder/FinderModels.swift`). The model only uses codes for the **brand the user picked**; if `scope.brandID` is nil, ask for a brand (reuse `BrandPicker`). |
| `HitsView()` and `HitRow(hit:)` | `ContentView.swift`, `RemotesListView.swift` | List of `RemoteStore.hits`: send again, add to a remote (`RemoteStore.addToRemote`), clear. |
| `MacroEditorView(macroID: UUID?)` | `ContentView.swift` | Edit/create a `Macro` (`App/Data/RemoteStore.swift`): name, icon, steps picked from saved remotes' buttons (presses, delay), repeat count / interval, start delay. Run via `MacroRunner` (`App/IRForgeApp.swift`). |

These are **out of date** and need updating to the current APIs:

- `App/UI/FinderViews.swift` was written against an older engine. The current APIs, in `App/Finder/FinderModels.swift` and `App/Finder/TryItem.swift`, are:
  - `HalvingModel(items: [TryItem], context: SearchContext, db:, tx:)`; `found` returns a `TryItem`.
  - `BruteForceModel(items:context:db:tx:)` has no sweep mode any more. `FinderScope.items(in:)` builds the item list.
  - `ContentView.swift` calls `HalvingScreen(source: .scope(FinderScope))`, `HalvingScreen(source: .remotes([Int], DeviceCategory, TestButton))` and `BruteForceScreen(scope: FinderScope)`. Make `FinderViews.swift` match.
  - `FoundView` should take a `TryItem`, and should:
    - build the full remote with `app.assembledRemote(around: item.candidate, category:)`;
    - save the code as a `Hit` via `store.addHit(...)`.
- `App/UI/SettingsView.swift`: check it against the current `IRTransmitter`. It may compile already. Restyle it to match `Theme.swift` if it looks out of place.
- `Tests/IRForgeTests/IRForgeTests.swift`: these were written before the latest search changes. Update them if needed, and add a few `ModelSearch` cases: typo brand ("samsng"), category word ("samsung tv"), model-prefix brand ("KD-65X85J" → Sony), size prefix ("hisense 55").

Expect ordinary compile errors throughout (typos, API mismatches, Swift 6 concurrency warnings). The project uses `SWIFT_VERSION 5.0`; keep it that way.

## Scope decisions (from the user)
- The automatic finders exist to identify the user's **own** device's code: Quick Find (halving search) and Brute Force (stop when it reacts, then narrow down).
- **Don't add** "turn off everything nearby" style power sweeps, or protocol address/command-space sweeps. The universal remote stays limited to one chosen brand.
- AC remotes and an Apple Watch app aren't wanted.

## Design
Use `App/UI/Theme.swift`: `card()`, `IconBadge`, `PrimaryButtonStyle`/`SoftButtonStyle`, `ProgressRing`, `DongleStatusPill`, `FeatureCard`, `ToolTile`. The remote screen (`RemoteView.swift`) is always dark; other screens use the grouped background with cards.

## Once it compiles
1. Run `./scripts/mac_build.sh test` until it passes.
2. Have the user plug in the iPhone and run `./scripts/mac_build.sh`. In Xcode: IRForge target ▸ Signing & Capabilities ▸ Team (their developer account), pick the iPhone, ⌘R.
3. On first install the iPhone needs Developer Mode on (Settings ▸ Privacy & Security ▸ Developer Mode).
4. Hardware check: with the dongle plugged in and the volume at max, use Settings ▸ Calibrate on the user's TV. `python3 tools/make_test_wavs.py` also writes test WAVs that can be played from the Files app.
