// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI

/// Where the data comes from and under which licence, as the data owners ask for it (OpenStreetMap: "© OpenStreetMap contributors" with the licence;
/// the terrain tiles and the elevation service name their sources), plus the licence of the app and a note about other people's trademarks.
/// The same text is in `NOTICE.md`.
struct CreditsView: View {
    /// The credit lines the terrain tile project requires, word for word (tilezen/joerd, docs/attribution.md).
    private static let terrainCredits = [
        "ArcticDEM terrain data DEM(s) were created from DigitalGlobe, Inc., imagery and funded under National Science Foundation awards 1043681, 1559691, and 1542736",
        "Australia terrain data © Commonwealth of Australia (Geoscience Australia) 2017",
        "Austria terrain data © offene Daten Österreichs – Digitales Geländemodell (DGM) Österreich",
        "Canada terrain data contains information licensed under the Open Government Licence – Canada",
        "Europe terrain data produced using Copernicus data and information funded by the European Union - EU-DEM layers",
        "Global ETOPO1 terrain data U.S. National Oceanic and Atmospheric Administration",
        "Mexico terrain data source: INEGI, Continental relief, 2016",
        "New Zealand terrain data Copyright 2011 Crown copyright (c) Land Information New Zealand and the New Zealand Government (All rights reserved)",
        "Norway terrain data © Kartverket",
        "United Kingdom terrain data © Environment Agency copyright and/or database right 2015. All rights reserved",
        "United States 3DEP (formerly NED) and global GMTED2010 and SRTM terrain data courtesy of the U.S. Geological Survey"
    ]

    var body: some View {
        List {
            Section {
                Text("© OpenStreetMap contributors")
                Text("Roads, paths, buildings, water and land cover in the live view and the routes that follow trails come from OpenStreetMap. The data is available under the Open Database License (ODbL).")
                    .font(.footnote).foregroundStyle(.secondary)
                Link("openstreetmap.org/copyright", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
            } header: { Text("Map data") }

            Section {
                Text("Terrain Tiles on AWS, made by Mapzen from these sources:")
                ForEach(Self.terrainCredits, id: \.self) { line in
                    Text(line).font(.footnote).foregroundStyle(.secondary)
                }
                Link("Terrain data sources and licences", destination: URL(string: "https://github.com/tilezen/joerd/blob/master/docs/attribution.md")!)
            } header: { Text("Terrain") }

            Section {
                Text("Heights of imported routes: Open-Meteo.com elevation API (CC BY 4.0).")
                Text("Produced using Copernicus WorldDEM-90 © DLR e.V. 2010-2014 and © Airbus Defence and Space GmbH 2014-2018 provided under COPERNICUS by the European Union and ESA; all rights reserved.")
                    .font(.footnote).foregroundStyle(.secondary)
                Link("open-meteo.com", destination: URL(string: "https://open-meteo.com/")!)
                Text("If you choose Open Topo Data in the elevation settings, heights come from opentopodata.org: EU-DEM (produced using Copernicus data and information funded by the European Union), SRTM (NASA, U.S. Geological Survey), ASTER GDEM (a product of METI and NASA) or the Mapzen terrain data above.")
                    .font(.footnote).foregroundStyle(.secondary)
                Link("opentopodata.org", destination: URL(string: "https://www.opentopodata.org/")!)
            } header: { Text("Elevation lookup") }

            Section {
                Text("ErgoLab is open-source software under the MIT licence (the name, icon and logo are not part of that licence). Copyright © 2026 Christian Brunner.")
                Text("ErgoLab is an independent app. It is not affiliated with, sponsored or endorsed by any manufacturer or service named in it. Product names and trademarks belong to their owners and are used only to say which devices and file formats work with the app.")
                    .font(.footnote).foregroundStyle(.secondary)
            } header: { Text("About") }
        }
        .navigationTitle("Credits")
    }
}
