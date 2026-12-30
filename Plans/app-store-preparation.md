# App Store preparation: ErgoLab

Draft text and answers. Updated 29 Nov 2026 (network note added 20 Dec 2026, status checked 20 Dec evening) for ErgoLab (cycling and running, local files and iCloud Drive).
Replace the placeholders (support URL, privacy URL) before submitting.

## Name and trademark

The rights and trademark record is in `Plans/release-rights-review.md`.

- The app is called **ErgoLab** (bundle ID `com.cbrunner.ergolab`, iCloud container `iCloud.com.cbrunner.ergolab`). Do **not**
  use "Renpho", "AI Gym", "NordicTrack" or "iFIT" in the app name, subtitle or keywords: they are the vendors' marks.
- Check "ErgoLab" for availability in App Store Connect and in the trademark registers (classes 9 and 41) before submitting.
- Describe compatibility factually in the description ("works with Bluetooth FTMS indoor bikes, including the RENPHO
  R-Q002, and FTMS treadmills"). Mentioning a compatible product by name is normally fine; implying an endorsement is not.
- The app ships its own artwork and its own workout titles and texts; seven effort tables follow another app's charts (rights record:
  `Plans/release-rights-review.md`).

## Listing (draft)

**Subtitle (30 characters):** Bike and treadmill workouts

**Promotional text:** Structured workouts, FTP tests, an execution score and ride history for your Bluetooth indoor bike or treadmill. Your data stays on your device and in your own iCloud Drive.

**Description:**

Turn any Bluetooth (FTMS) indoor bike or treadmill into a structured training partner.

- Built-in workouts for cycling and running, in categories such as fat burning, endurance, threshold, climbing, HIIT and recovery
- Build your own workouts with loops, or import .zwo workout files and FIT or TCX activity files from other apps and sports watches
- FTP tests for bikes: 20-minute and ramp, with your result saved to your profile
- Live ride screen with power or speed and incline, heart rate, distance and a scrolling plan chart that shows what you actually achieved, in portrait and landscape
- Speed, incline and power buttons you can press at any time; pick one and it overrides the workout until you tap "Follow workout"
- Automatic resistance control that chases your target power, on bikes that cannot hold a target themselves
- An execution score for every workout: how closely you followed the plan
- Connect heart-rate straps, power meters and cadence sensors
- Reports by day, week, month and year, a weekly goal and streaks
- Export rides as FIT files for your other training apps, and save workouts to Apple Health
- Optional sync of your files to your own iCloud Drive; no account, no ads, no tracking

Tested with the RENPHO R-Q002 bike and a NordicTrack treadmill with the NordicFTMS add-on. Other FTMS machines should work; resistance control and starting or stopping the belt depend on the machine.

**Keywords (100 characters):** cycling,running,treadmill,indoor,bike,FTP,workout,trainer,power,Bluetooth,interval,zwo,FIT,heart rate

No third-party brand in the name, subtitle or keywords (Apple rejects these under 2.3.7 and 5.2.1). Product names appear only in the description, once, as compatibility statements ("tested with the RENPHO R-Q002 bike"), with the disclaimer line below. Do not mention Zwift, Strava, Garmin or TrainingPeaks anywhere in the listing.

**Category:** Health & Fitness. **Age rating:** 4+.

## Privacy answers

- **Data collection:** none. No analytics, no accounts, no servers of ours. The answer depends on how the services below keep logs: see `docs/APP_STORE.md`.
- **Tracking:** none.
- **Network:** the optional iCloud Drive sync copies files into the user's own iCloud container through the system; nothing is sent to the developer.
  **Changed since 29 Nov:** the live view (Playground tab) and course routing do make requests: elevation tiles (AWS Terrain Tiles), map data from public Overpass servers (sent: a box of coordinates around the route; no account, no user id) and, for course building, route lookups. Before submitting, the privacy answers, the description ("no network" is no longer true) and the privacy policy text must say this, and the attribution (OpenStreetMap, ODbL; terrain tiles) must be on a credits screen. Decide whether the live view ships in the first release.
- `App/PrivacyInfo.xcprivacy` declares no tracking, no collected data and one required-reason API (UserDefaults, reason
  CA92.1: the app reads and writes its own settings).
- **Privacy policy URL:** App Store Connect requires one even for apps that collect nothing. A one-page statement is
  enough: "ErgoLab stores your profile, workouts and rides on your device, and, only if you switch it on, in your own iCloud
  Drive. It does not collect, share or transmit personal data to the developer. Health data is written to Apple Health only
  with your permission and is never read."

## Permissions the review will look at

| Permission | Why (shown to the user) |
|---|---|
| Bluetooth | Connect to the bike or treadmill and to heart-rate, power and cadence sensors |
| Health (share) | Save indoor cycling and running workouts with power, speed, distance, heart rate and energy |
| Health (read) | None requested (`read: []`). `NSHealthShareUsageDescription` says so in plain words; the `healthkit.access` entitlement is empty. Removing the key altogether is possible but should be tested on a device first |
| iCloud Documents | Optional copy of rides, workouts and profile into the user's own iCloud Drive folder "ErgoLab" |
| Background mode: Bluetooth | Keep receiving machine data while the screen is locked during a ride |

## Review notes (paste into App Store Connect)

"The app talks to Bluetooth indoor bikes and treadmills. Reviewers without a machine can still check the profile, workout
library, workout builder, reports and the ride screen: start any workout and the ride screen opens without a machine
(values stay at zero). Apple Health access is only requested when saving a finished ride. iCloud sync is off by default."

The code allows this (starting a ride never requires a connected machine; commands are skipped when none is connected).
Confirm once on a device before submitting.

## Before submitting

1. The bundle ID is set in `project.yml` (`com.cbrunner.ergolab`), the team in `Config/Local.xcconfig` (not in git); confirm both in Xcode.
2. Replace any placeholder app icon and launch artwork in `App/Assets.xcassets` with your own.
3. Test on a real iPhone and iPad: Bluetooth, Health save, FIT share, iCloud sync on two devices, rotation, dark and light theme.
4. Known limits to mention in the description or notes: NordicFTMS treadmills cannot be started, stopped or set to speed 0 over
   Bluetooth (the app says so on the ride screen and at the end of a run); the slowest belt speed is 1.4 km/h.
5. Archive, validate in Xcode, upload to TestFlight, test with real riders and runners before the first submission.

## Status of the live view for the listing (20 Dec 2026, evening)

- The live view (Playground tab) is still a spike: it compiles and its unit tests pass (569 tests in the package on 20 Dec, 14:25), but it has not been judged on a device; it should not be named in the listing or the screenshots until it has.
- Its network use is unchanged since the 20 Dec note above: elevation tiles (AWS Terrain Tiles), OpenStreetMap data through public Overpass servers, Open-Meteo for the heights of imported routes (the app loads no weather). The map objects added on 20 Dec (signs, furniture, landmarks, railway and pier details) come from the same Overpass query, so no new service has to be named in the privacy answers.
- If the live view ships in 1.0, the attribution (OpenStreetMap, terrain tiles) in the credits screen and in the live view must stay, and the decision on an own map server in `Plans/release-rights-review.md` (map servers) has to be taken first.
