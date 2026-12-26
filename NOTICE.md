# ErgoLab: notices, credits and trademarks

Copyright (c) 2026 Christian Brunner. The source code and the documentation are under the MIT licence (`LICENSE`, SPDX `MIT`), **except the name and
artwork described next**. This file also lists the data, services and formats the app uses and what has to be said about them.
The data credits are shown in the app too (Me > Credits and licences, and on the live view screen).

## Not covered by the MIT licence: name and artwork

All rights reserved, Copyright (c) 2026 Christian Brunner:

- the name "ErgoLab" as the name of an app or service,
- the app icon and the launch logo: `Branding/*.svg`, `App/Assets.xcassets/AppIcon.appiconset/*.png` and
  `App/Assets.xcassets/AppLaunchLogo.imageset/*.png`.

You may keep these files in an unmodified copy or fork of the repository and build the app with them for your own use. If you distribute your own version
of the app, give it another name, icon and logo. You may always say truthfully that your work is based on ErgoLab.

## Third-party code

No third-party source file, package or library is included; the app uses Apple's system frameworks (SwiftUI, SwiftData, CoreBluetooth, HealthKit, MapKit,
RealityKit, AVFoundation, Charts). Formats, protocols and well-known algorithms were implemented for this project from public descriptions:

- **FIT writer and reader, `.zwo` and TCX readers, FTMS decoder:** from public descriptions of the formats. The FIT checksum uses the 16-entry table
  published with the FIT protocol.
- **Tacx FE-C over Bluetooth** (`FEC.swift`) and **DIRCON** (`Tools/BikeTracer`): message layouts, code numbers and UUIDs are facts of the protocols. The open-source
  projects pycycling (MIT), qdomyos-zwift (GPL-3.0) and SmartSpin2k (GPL-2.0) were used as references for those facts; none of their code is included.
- **General algorithms:** SplitMix64 (public domain reference implementation), value noise, ear clipping, the ACSM running equation.

## Data and services

The repository contains no map or elevation data; the app loads it while it runs.

| What | Source | Licence and what is required |
|---|---|---|
| Roads, paths, buildings, water, land cover (live view), trail routing | OpenStreetMap, read from public Overpass servers | Open Database License (ODbL) 1.0. Credit: "© OpenStreetMap contributors", with a pointer to https://www.openstreetmap.org/copyright. Pictures made from the data are produced works; a database made from it has to be shared under the same licence |
| Terrain heights (live view) | Terrain Tiles on AWS (Mapzen), https://registry.opendata.aws/terrain-tiles | The credit lines below are required (https://github.com/tilezen/joerd/blob/master/docs/attribution.md) |
| Heights of imported routes | Open-Meteo.com elevation API | CC BY 4.0; the free API is for non-commercial use (a commercial release needs the paid plan). Produced using Copernicus WorldDEM-90 © DLR e.V. 2010-2014 and © Airbus Defence and Space GmbH 2014-2018 provided under COPERNICUS by the European Union and ESA; all rights reserved. |
| Heights of imported routes (optional) | Open Topo Data, https://www.opentopodata.org | Depends on the chosen dataset: EU-DEM (produced using Copernicus data and information funded by the European Union), SRTM (NASA, U.S. Geological Survey), ASTER GDEM (a product of METI and NASA), Mapzen (credit lines below) |
| Routes between waypoints | Apple Maps (MapKit directions), and the app's own router on OpenStreetMap data | Apple Developer Program License Agreement, Apple Maps terms |
| Heart rate, power, cadence, machine control | Bluetooth GATT profiles (FTMS, heart rate, cycling power, cycling speed and cadence) | Public Bluetooth SIG specifications; no Bluetooth logo is used |
| Ride files | FIT, TCX, `.zwo` | FIT is used under Garmin's FIT protocol terms; no SDK code is included |

Required credit lines of the terrain tiles:

- ArcticDEM terrain data DEM(s) were created from DigitalGlobe, Inc., imagery and funded under National Science Foundation awards 1043681, 1559691, and 1542736
- Australia terrain data © Commonwealth of Australia (Geoscience Australia) 2017
- Austria terrain data © offene Daten Österreichs – Digitales Geländemodell (DGM) Österreich
- Canada terrain data contains information licensed under the Open Government Licence – Canada
- Europe terrain data produced using Copernicus data and information funded by the European Union - EU-DEM layers
- Global ETOPO1 terrain data U.S. National Oceanic and Atmospheric Administration
- Mexico terrain data source: INEGI, Continental relief, 2016
- New Zealand terrain data Copyright 2011 Crown copyright (c) Land Information New Zealand and the New Zealand Government (All rights reserved)
- Norway terrain data © Kartverket
- United Kingdom terrain data © Environment Agency copyright and/or database right 2015. All rights reserved
- United States 3DEP (formerly NED) and global GMTED2010 and SRTM terrain data courtesy of the U.S. Geological Survey

## Trademarks

Product and company names in the app, the source code and the documents belong to their owners. They are used only to say which machines, services and file
formats the software works with. ErgoLab is an independent project, not affiliated with, sponsored or endorsed by any of them. Among the names used:

- RENPHO; NordicTrack and iFIT; Tacx, Garmin, Garmin Connect, FIT and ANT+ (Garmin and its subsidiaries); Wahoo and KICKR; Zwift; Strava
- Apple, iPhone, iPad, iCloud, Apple Health and Apple Maps (Apple Inc.); Bluetooth (Bluetooth SIG, Inc.); OpenStreetMap (OpenStreetMap Foundation)
- TrainingPeaks, Training Stress Score, TSS, Normalized Power, NP, Intensity Factor and IF (registered trademarks of TrainingPeaks). The app does not show these
  metric names: it says "weighted average power" and "training load". Some identifiers in the code (`normalizedPower`, `tss`) keep the technical short names,
  because saved files use them.

No logo, icon, picture, sound or text of a manufacturer, an app or a game is included. The sounds are generated in code.
