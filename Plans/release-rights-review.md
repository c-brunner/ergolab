# ErgoLab: rights, licences and trademarks

Record of the rights check of the whole repository. First version 20 Dec 2026, done again from the files and the git history on 26 Dec 2026 before
making the source public. A technical check, **not legal advice**.

## Result by subject

| Subject | State |
|---|---|
| Licence of the code and documents | MIT, holder Christian Brunner, 2026. SPDX tag and copyright line in every Swift file, script and hand-written YAML file |
| Name, icon, launch logo | Own work, excluded from the MIT licence (`NOTICE.md`, `Branding/README.md`) |
| Third-party code | None included. The DIRCON and Tacx FE-C code was compared with qdomyos-zwift (GPL-3.0), SmartSpin2k (GPL-2.0) and pycycling (MIT) on 26 Dec: same protocol numbers, different structure and code; the names of the DIRCON response codes are now worded independently |
| Built-in workouts | Titles and texts written for the project. Effort tables too, except seven that follow another app's charts (`fat.burning30`, `cad.wake30`, `fat.continuous45`, `str.sprint15`, `end.pyramid35`, `hiit.challenge30`, `end.pyramid30e`): replaced on 26 Dec, restored on 30 Dec by the owner's decision, because a training plan as such is not protected by copyright. Their titles and texts stay the project's own |
| Texts in the app | Written for the project; coaching hints and three goal descriptions were revised on 26 Dec |
| Titles with "Spin" | Renamed (Easy Legs, Express Ride, Fast Feet); "spinning" in descriptions is now "pedalling". SPIN and SPINNING are claimed as trademarks for indoor cycling |
| Metric names of TrainingPeaks | Not shown in the app or the store texts; internal identifiers stay because saved files use them |
| Names of machines and services | Compatibility statements only, with a non-affiliation notice |
| Terrain, elevation and map credits | Required credit lines complete in `NOTICE.md` and in the app (`CreditsView`) since 26 Dec |
| Fonts, photographs, music, sounds, 3D models | None from others; sounds and models are generated in code |
| Secrets | No keys, certificates or tokens found in the files or the git history (pattern search) |

## Rules for changes

- No code copied from other projects. GPL projects may be read for protocol facts only.
- No titles, texts or pictures from another app. No further effort curves from another app without a decision of the owner (the seven above are decided).
- Avoid as names or titles: Spin, Spinning, Normalized Power, NP, Training Stress Score, TSS, Intensity Factor, IF, and the programme names of other platforms.
- No manufacturer or service name in the app name, subtitle, keywords or screenshots. No logos.
- A new data source gets its credit in `NOTICE.md` and `CreditsView` in the same commit.
- Do not publish a database made from OpenStreetMap answers unless it is under the ODbL.

## To settle before an App Store release

- **App name:** ERGOLAB is registered in the USA for ergonomics testing of tools (no. 5194542, class 42) and for chairs (no. 6421900, class 20), and Kingfar sells a
  research platform called ErgoLAB. No fitness app of that name was found. Search EUIPO, DPMA, the Austrian register and USPTO (classes 9, 28, 41, 42).
- **Map servers:** the public Overpass servers are meant for small use. A wide release needs an own server or an agreement.
- **Apple Maps:** routes from MapKit directions are saved as courses and drawn outside an Apple map. Check this against the Apple Maps terms, or use the OpenStreetMap router first.
- **Bluetooth:** check whether the Bluetooth SIG declaration for profile client apps is needed.
- **Open-Meteo:** the free API is for non-commercial use. A paid app needs the paid plan.
- **Privacy answers:** see `docs/APP_STORE.md`.

## Sources

- TrainingPeaks trademarks: https://www.trainingpeaks.com/about-us/
- Terrain tile credits: https://github.com/tilezen/joerd/blob/master/docs/attribution.md
- Copernicus DEM notice: https://dataspace.copernicus.eu/explore-data/data-collections/copernicus-contributing-missions/collections-description/COP-DEM
- OpenStreetMap: https://www.openstreetmap.org/copyright, https://osmfoundation.org/wiki/Attribution; Overpass servers: https://wiki.openstreetmap.org/wiki/Overpass_API
- Open-Meteo terms: https://open-meteo.com/en/terms
- SPIN and SPINNING: https://ipwatchdog.com/2021/04/04/peloton-wants-cancel-mark-spinning-generic-ttab-rarely-granted-petition/id=131790/
- ERGOLAB: https://trademarks.justia.com/870/80/ergolab-87080796.html, https://trademark.justia.com/901/81/ergolab-90181810.html
- Apple review guidelines 2.3.7 and 5.2: https://developer.apple.com/app-store/review/guidelines/
- Bluetooth SIG, profile client apps: https://support.bluetooth.com/hc/en-us/articles/360049491611
