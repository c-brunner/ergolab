# App Store listing

Text for App Store Connect, ready to paste. Character limits are Apple's; the counts below were measured on this text
(re-check them if you edit). Language: English (U.S.). Supporting notes (privacy answers, permissions, review notes,
checklist) are in `APP_STORE.md`.

| Field | Limit | Used |
|---|---|---|
| App name | 30 | 7 |
| Subtitle | 30 | 25 |
| Promotional text | 170 | 147 |
| Description | 4000 | 3881 |
| Keywords | 100 | 96 |
| What's New | 4000 | 340 |

## App name

```
ErgoLab
```

Check that the name is free in App Store Connect. Do not use "Renpho" or "AI Gym" anywhere in the name, subtitle or
keywords (see `APP_STORE.md`).

## Subtitle

```
Bike & treadmill workouts
```

## Promotional text

Can be changed at any time without a new review.

```
Structured cycling and running workouts, FTP and threshold tests, live charts and history for your Bluetooth bike or treadmill. No account, no ads.
```

## Description

```
Turn your Bluetooth indoor bike or treadmill into a structured training partner. ErgoLab connects over Bluetooth (FTMS), runs your workout, controls the machine for you and keeps a complete history. No account, no subscription, no ads.

TWO SPORTS, ONE APP
Cycling workouts target power as a percentage of your FTP. Running workouts target belt speed as a percentage of your threshold pace, with an optional incline. Switch between cycling and running at any time; your workouts, favourites and history are kept separate for each sport.

93 BUILT-IN WORKOUTS
- 72 cycling workouts: fat burning, endurance, threshold, climbing, HIIT, strength, cadence and recovery, from steady rides and ramps to long intervals, race simulations and climbs
- 21 running workouts: fat burning, endurance, threshold, climbing, HIIT and recovery, including hill and hike sessions
- Edit any built-in workout and reset it later
- Star your favourites for quick access from Home

BUILD AND IMPORT
- A workout builder with steps, ramps and loops, and a live preview chart
- Import .zwo workout files
- Turn a ride or run recorded elsewhere (FIT or TCX file) into a custom workout

TESTS THAT SET YOUR TARGETS
- FTP tests for cycling: 20-minute and ramp
- A 30-minute threshold speed test for running that sets your threshold pace
- The result is saved to your profile and all workout targets follow it

A RIDE SCREEN BUILT FOR TRAINING
- Live power, cadence, speed, distance, heart rate, resistance or incline, timer and energy
- A workout chart with your achieved line, plus the planned incline for running and your heart rate when a strap is connected
- Coaching hints for the current step
- Portrait and landscape layouts on iPhone, iPad split view and Stage Manager
- An unfinished ride is recovered after a crash or a closed app

MACHINE CONTROL
- Bikes: ERG mode, with automatic resistance control that chases your target watts on bikes that cannot hold a target power themselves. Manual resistance and per-bike calibration are included.
- Treadmills: target speed and incline are sent when a step changes, so your own adjustments on the console stay until the next step. Set your own speed and incline limits.
- At the end of a workout the machine eases down to its lowest speed or resistance
- A separate default machine for cycling and for running, all set up on one Devices tab
- Connect heart-rate straps and other Bluetooth sensors, and choose for which sport each is used
- A 5-4-3-2-1-GO count-in while the machine and sensors connect; everything is released when the workout ends, so you can use the same machine from your iPhone and your iPad

AFTER THE WORKOUT
- Summary with execution score and an interactive chart: switch speed, power, cadence, incline, heart rate and the planned target on and off, and open the chart full screen
- History and reports by day, week, month and year
- Weekly goal and streaks
- Export FIT files for your other training apps
- Save workouts to Apple Health (ErgoLab only writes workouts and reads nothing from Health)

YOUR DATA STAYS YOURS
- No account, no ads, no tracking, no analytics
- Everything is stored on your device; every ride and workout is also kept as a file (FIT and JSON)
- Optional iCloud Drive sync restores your rides and workouts on another device

COMPATIBILITY
- Works with Bluetooth FTMS indoor bikes and treadmills. Tested with the RENPHO R-Q002 bike and with a NordicTrack X16 treadmill running the community NordicFTMS add-on.
- Tacx NEO 2T and other Tacx trainers that use FE-C over Bluetooth are supported (not yet tested on a real trainer); on a course they can simulate the route's slope.
- Treadmills that cannot be started or stopped over Bluetooth show a notice, and you press stop on the machine.
- Other FTMS machines should work; what the machine accepts (target power, resistance level, speed, incline) depends on the machine.
- Bluetooth and Apple Health need a real device. ErgoLab is an independent app and is not affiliated with or endorsed by RENPHO, NordicTrack, Tacx, Garmin or any other manufacturer.
```

## Keywords

Comma-separated, no spaces after the commas. Words already in the name or subtitle are not repeated here because Apple
indexes them anyway.

```
cycling,running,indoor,FTP,trainer,power,cadence,Bluetooth,FTMS,interval,zwo,FIT,heart rate,HIIT
```

## What's New (first release)

```
First public release.

- 93 built-in workouts for cycling and running
- Workout builder, .zwo workout import, FIT and TCX ride import
- FTP tests and a running threshold speed test
- Live ride screen with chart, heart rate and incline
- Multi-metric reports with full-screen charts
- FIT export, Apple Health, optional iCloud Drive sync
```

## Other fields

- **Primary category:** Health & Fitness. **Secondary category:** Sports.
- **Age rating:** 4+.
- **Price:** free, no in-app purchases (decide before submitting).
- **Support URL, privacy policy URL:** required, see the privacy section in `APP_STORE.md`. **Marketing URL:** optional.
- **Copyright:** 2026 Christian Brunner
- **Device families:** iPhone and iPad.

## Screenshots to capture

iPhone 6.9" and iPad 13" are required; the others can be derived from them. Suggested order, with the caption to put on each:

1. Home with the weekly goal and suggestions. "Your training, one tap away"
2. Workout library for cycling. "72 cycling workouts"
3. Workout library for running with incline in the previews. "21 running workouts with incline"
4. Workout builder with the preview chart. "Build your own or import .zwo files"
5. Ride screen, portrait, with the chart and heart rate. "Live power, heart rate and coaching"
6. Ride screen, landscape on a treadmill. "Speed and incline, on schedule"
7. Ride report chart with the metric buttons. "Switch any metric on or off"
8. Reports (week or month). "Progress, goal and streak"

Use demo data (a fresh profile with a few rides) and avoid showing a real name, location or Health data.

## Claims to keep true

The description only states what the app does today. Re-read it before each release, especially:

- the workout counts (72 cycling, 21 running; they come from `BuiltInCatalog`),
- the tested hardware (R-Q002 and X16 with NordicFTMS), which is what has been verified on real machines,
- "reads nothing from Health" (the app requests no read types),
- the end-of-workout ease-down, which still needs a hardware check on both machines (see the open items in `README.md`).
