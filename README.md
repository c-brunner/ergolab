# ErgoLab

Open-source, local-first training app for indoor bikes and treadmills. It works with any **FTMS bike** or **FTMS treadmill** over
Bluetooth, supports the **Tacx NEO 2T** trainer (not yet tried on a real one), and has been tested with the RENPHO R-Q002 bike and with a NordicTrack X16 treadmill running the community NordicFTMS add-on.
iPhone and iPad, iOS 27, no backend, no account. ErgoLab is an independent project; it is not affiliated with or endorsed by any
manufacturer named here (see "Licence, trademarks and data" below).

## What it does

**Two sports, one workout model.** Cycling workouts target power (percent of your FTP); running workouts target belt
speed (percent of your threshold pace) and optional incline. Everything else (builder, loops, ramps, charts, favourites,
editing built-ins, `.zwo` workout import, ride import, reports) works the same for both.

- **Machines:** connects to a bike or treadmill over Bluetooth (FTMS, or FE-C for the Tacx NEO 2T). You choose a default machine for cycling and one for running (Devices tab), and the type is detected from the data the
  machine sends. Heart-rate straps and other sensors can be added. The app connects to your machine and sensors when a workout starts and lets go when it ends, so you can use the same machine from an iPhone and an iPad without disconnecting first.
- **Bikes:** ERG mode with a closed-loop fallback for bikes that ignore target power (the R-Q002 only takes a resistance
  level, so the app controls resistance itself to hold the target watts), plus manual resistance and per-bike calibration.
- **Treadmills:** target speed and incline are sent when a segment changes, so your own adjustments on the console stay
  until the next segment. Speed and incline limits are yours to set (Devices tab). Treadmills that cannot be
  started or stopped over Bluetooth (the X16 via NordicFTMS) show a notice, and at the end of a run the app slows the belt to
  its lowest speed and tells you to press stop on the treadmill, because the app cannot stop it.
- **Workouts:** 72 cycling workouts and 27 running workouts (steady rides, ramps, long intervals, race simulations, climbs, cadence drills, hill and hike sessions), a workout builder, `.zwo` workout file import, and import of
  a ride recorded elsewhere (FIT or TCX file) as a custom workout. Built-in workouts can be edited and reset.
- **Tests:** FTP tests (ramp and 20-minute) for cycling, and a 30-minute **threshold speed test** for running that sets your
  threshold pace from the result.
- **Ride screen:** portrait and landscape layouts (also iPad split view and Stage Manager), a 5-4-3-2-1-GO count-in while the machine and sensors connect, live tiles, a workout chart
  with the achieved line, coaching hints, and crash recovery of an unfinished ride.
- **After the ride:** summary with charts and execution score, history, reports (daily to yearly, with Swift Charts), weekly
  goal and streak, FIT export for other training apps, and Apple Health (the app only writes workouts, it reads nothing).
- **Backup and sync:** every ride and workout is also kept as a file (FIT and lossless JSON). Optional iCloud Drive sync
  restores items on another device and propagates deletions. There is no CloudKit; the SwiftData store is always the master copy.

## Screenshots

Taken in the iOS simulator with made-up demo data. Maps: Apple Maps.

**Choose a workout and ride it**

<table>
<tr>
<td width="33%" align="center" valign="top"><img src="docs/screenshots/workout-library.png" width="260" alt="Workout Library with cards for each training goal"><br>Workout selection by training goal</td>
<td width="33%" align="center" valign="top"><img src="docs/screenshots/workout-view.png" width="260" alt="Ride screen with timer, workout chart, live values and power column"><br>Workout view</td>
</tr>
</table>

**Create your own**

<table>
<tr>
<td width="33%" align="center" valign="top"><img src="docs/screenshots/workout-builder.png" width="260" alt="Workout builder with a preview chart and editable segments"><br>Workout builder</td>
<td width="33%" align="center" valign="top"><img src="docs/screenshots/course-builder.png" width="260" alt="Course builder with a route drawn on a map"><br>Course drawn on the map</td>
</tr>
</table>

**Look back**

<table>
<tr>
<td width="33%" align="center" valign="top"><img src="docs/screenshots/ride-history.png" width="260" alt="Reports tab with totals and the list of past rides"><br>Ride history</td>
<td width="33%" align="center" valign="top"><img src="docs/screenshots/ride-summary.png" width="260" alt="Ride summary with power chart and execution score"><br>Ride summary</td>
<td width="33%" align="center" valign="top"><img src="docs/screenshots/reports.png" width="260" alt="Reports tab with a weekly time chart"><br>Weekly reports</td>
</tr>
</table>

## Get it running

```bash
swift test                      # core logic: FTMS parsing, workout engine, tests, FIT export, reports, sync plans
brew install xcodegen
xcodegen generate               # creates ErgoLab.xcodeproj from project.yml
open ErgoLab.xcodeproj
```

Before the first run, create `Config/Local.xcconfig` (ignored by git) with the line `DEVELOPMENT_TEAM = <your team ID>`, and set the bundle identifier prefix in `project.yml` (`project.yml.example` shows every place with placeholders). If you change the bundle
ID, also change the iCloud container name (three entitlement keys and `NSUbiquitousContainers`). Bluetooth and HealthKit
need a real device; the simulator has no Bluetooth.

`swift test` needs the full Xcode toolchain (the tests use Swift Testing, whose macro plugin is not part of the Command Line
Tools). If you see "plugin for module 'TestingMacros' not found", select Xcode once:

```bash
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
swift test
```

or run one command with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test`, or run the tests in Xcode
(Cmd-U in the app project, or open `Package.swift` and use Product > Test). CI (`.github/workflows/ci.yml`) runs both
`swift test` and `xcodebuild test`.

The package and the app both build in Swift 6 language mode (`project.yml`).

## Releasing to TestFlight

Push a version tag that is on `main`: `git tag v0.2.0 && git push origin v0.2.0`. The `TestFlight` workflow builds the app and uploads it to App Store Connect (version from the tag, build number from the build time). Needs four repository secrets: `APPLE_TEAM_ID` (your team ID), `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_KEY` (the App Store Connect API key, `.p8` as text or base64, Admin or App Manager role). Certificates and profiles are created by Xcode through that key and are never stored in the repository. Details: `ARCHITECTURE.md` section 9.1.

## Layout

- `Sources/ErgoLabKit`: pure-Swift core with no UI, unit-tested: FTMS parsing, workout model and engine, power and treadmill
  control plans, resistance control, FTP and threshold tests, execution score, sample building and storage, energy, FIT
  encoder, reports, sync plans, `ProfileStore`.
- `Tests/ErgoLabKitTests`: Swift Testing suites, one file per area (core, sync, rides, treadmills, bike control, analysis).
- `App/`: SwiftUI app, organised by role:
  - `Bluetooth/`: `MachineConnection`, the CoreBluetooth side for bikes and treadmills
  - `RideSession.swift`: the live ride (clock, targets, samples, finishing)
  - `Views/`: one file per screen (Home, Workout Library (`DiscoveryView`), Course Library and course editor, Favourites, My workouts, builder, ride, summary, reports, profile, ...)
  - `Persistence/`: SwiftData models, drafts, built-in overrides, treadmill limits
  - `Sync/`: local files, iCloud sync, profile stamp, archive reader
  - `Health/`: Apple Health export
  - `Settings/`, `Support/`: settings keys, shared profile store, logging, tuning constants
- `project.yml`: XcodeGen spec (Info.plist keys, background mode, HealthKit and iCloud entitlements)
- `Tools/BikeTracer`: separate macOS app that connects to a bike or FTMS treadmill (over Bluetooth, or over Wi-Fi with DIRCON), records what it sends, runs safe tests
  and produces a report for the Bluetooth work. See `Tools/BikeTracer/README.md`.
- `Plans/`: the live view plan, its progress log and a copy of the architecture document (`Tools/sync-plans.sh` keeps the copy equal); `CLAUDE.md`: standing rules for work in the repository
- `ARCHITECTURE.md`: design decisions, BLE findings for the R-Q002 and the X16, data and sync, roadmap, risks
- `docs/APP_STORE_LISTING.md`: App Store listing text, ready to paste; `docs/APP_STORE.md`: privacy answers, permissions, review notes

## Status

Feature-complete for a first beta. Most of the code has been written without a compiler in the loop, so expect small
build fixes on first open, and check behaviour on real hardware.

Verified on hardware: R-Q002 connection and resistance control; X16 with NordicFTMS (speed and incline commands, a full run).

Still open:
- NordicFTMS start, pause and stop: not supported over Bluetooth, and a test with the Bike Tracer's DIRCON tab (6 Dec 2026) found they do not work over DIRCON either, so a workout has to be started on the treadmill itself, treadmill pause behaviour, and what the belt
  does when the link drops
- Slope simulation on courses and the per-machine power adjustment (Devices > Cycling > Course control): written 25 Dec 2026, unit tested, not tried on hardware (Tacx NEO 2T first)
- Tacx NEO 2T: written from published protocol sources, needs a first ride on a real trainer (checklist in `ARCHITECTURE.md` 4.2b)
- Bench-verify ERG and the resistance range on other bikes (use the Bike Tracer)
- Device checks for iCloud sync, Apple Health export, and the threshold test with the end-of-run belt slowdown

## Orientation

iPhone supports portrait and both landscapes, iPad all four (`project.yml`). The ride screen switches layout by aspect
ratio: portrait stacks timer, profile and tiles; landscape puts timer, profile and coaching hints on the left and compact
tiles, controls and steppers on the right.

## Licence, trademarks and data

- **Code and documentation:** MIT, Copyright (c) 2026 Christian Brunner, see `LICENSE`. Source files carry an SPDX tag. No third-party source code or packages are included.
- **Name and artwork:** the name "ErgoLab", the app icon and the launch logo are **not** covered by the MIT licence. If you distribute your own version,
  give it another name and icon (`NOTICE.md`).
- **Other people's names:** product and company names (RENPHO, NordicTrack, Tacx, Garmin, Wahoo, Zwift, Strava, Apple, Bluetooth, FIT and others) belong to their owners and are used only to
  say which machines and formats work with the app. No logos or artwork of any manufacturer are used.
- **Data:** map data © OpenStreetMap contributors (ODbL), terrain from Terrain Tiles on AWS (Mapzen), heights of imported routes from Open-Meteo.
  Details and the credits shown in the app: `NOTICE.md`.
- **Rights record:** `Plans/release-rights-review.md` lists what was checked and the rules for contributions.
- **Contributions** are accepted under the MIT licence; send only work that you wrote yourself or may license that way.
