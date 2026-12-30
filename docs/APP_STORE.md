# App Store preparation

Privacy answers, permissions, review notes and checklist. The listing text is in `APP_STORE_LISTING.md`. Replace the placeholders (name, support URL) before submitting.

## Name and trademark

- Do **not** use "Renpho" or "AI Gym" in the app name, subtitle or keywords: both are the vendor's marks. Use your own name
  (working title: "ErgoLab"; check availability in App Store Connect).
- Describe compatibility factually in the description ("works with Bluetooth FTMS indoor bikes, including the
  RENPHO R-Q002"). Mentioning a compatible product by name is normally fine; implying an endorsement is not.
- The app ships its own artwork and its own workout titles and texts; seven effort tables follow another app's charts (rights record:
  `Plans/release-rights-review.md`).

## Listing

The listing text (name, subtitle, promotional text, description, keywords, What's New, screenshots) is in
`APP_STORE_LISTING.md`.

## Header and search results images

`Branding/AppStoreHeader.svg` and `AppStoreSearch.svg` (export: `Branding/README.md`) are uploaded to the Asset Library and placed on version 1.0
(27 Dec 2026). They are reviewed with the version and show on iOS and iPadOS 27 and later. To replace one: version page, tab "Header and Search Results".

## Privacy answers

- **Data collection:** no analytics, no accounts, nothing is sent to the developer. The app does make network requests: elevation lookups (Open-Meteo,
  or Open Topo Data if chosen), terrain tiles (AWS), map data (public Overpass servers) and routes (Apple Maps). They send coordinates of a course, and
  the servers see the device's IP address. Whether the answer is "Data Not Collected" depends on Apple's definition (data used only to answer the request
  and not kept) and on how those services keep logs: check their privacy pages before answering, and name the services in the privacy policy.
- **Tracking:** none.
- `App/PrivacyInfo.xcprivacy` declares no tracking, no collected data and one required-reason API (UserDefaults, reason
  CA92.1: the app reads and writes its own settings).
- **Privacy policy URL:** App Store Connect requires one. Draft: "ErgoLab stores your profile, workouts and rides on your device and, only if
  you switch it on, in your own iCloud Drive. Nothing is sent to the developer. To look up heights, map data and routes, the app sends coordinates of the
  course to Open-Meteo or Open Topo Data, to Amazon Web Services (terrain tiles), to public OpenStreetMap Overpass servers and to Apple Maps; these services
  also see your IP address. Workouts are written to Apple Health only with your permission, and nothing is read from it."

## Permissions the review will look at

| Permission | Why (shown to the user) |
|---|---|
| Bluetooth | Connect to the exercise bike and heart-rate, power and cadence sensors |
| Health (share) | Save indoor cycling workouts with power, cadence, speed, distance, heart rate and energy |
| Health (read) | The app requests no read types (`read: []`), so `NSHealthShareUsageDescription` and the empty `healthkit.access` entitlement can be removed to avoid review questions |
| Background mode: Bluetooth | Keep receiving bike data while the screen is locked during a ride |

## Review notes (paste into App Store Connect)

"The app talks to Bluetooth indoor bikes. Reviewers without a bike can still check profile, workout library, workout
builder, reports and the ride screen: start any workout and the ride screen opens without a bike (values stay at zero).
Apple Health access is only requested when saving a finished ride."

The code allows this (starting a ride never requires a connected bike; commands to the bike are skipped when none is
connected). Confirm once on a device before submitting.

## Before submitting

1. Confirm the bundle ID in `project.yml` and the team in `Config/Local.xcconfig`.
2. Confirm that the App Store seller name matches the holder in `LICENSE`.
3. Test on a real iPhone and iPad: Bluetooth, Health save, FIT share, rotation, dark and light theme.
4. Archive, validate in Xcode, upload to TestFlight, test with real riders before the first submission.
