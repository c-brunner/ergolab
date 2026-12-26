// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// A well-known route, stored as a few waypoints only. The app turns it into a full course when the rider adds it:
/// Apple Maps routes between the waypoints along real roads and paths and a height lookup adds the elevation
/// (`BuiltInCourseResolver`, in the app). So nothing here is a recorded track, and no track data of Strava, Garmin
/// Connect or bergfex is used: the routes are public roads and paths that are known by their names.
public struct BuiltInCourse: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let region: String
    public let sport: Sport
    public let summary: String
    /// In riding order. A loop ends where it starts.
    public let waypoints: [GeoPoint]

    init(_ id: String, _ title: String, _ region: String, _ sport: Sport, _ summary: String, _ points: [(Double, Double)]) {
        self.id = id
        self.title = title
        self.region = region
        self.sport = sport
        self.summary = summary
        self.waypoints = points.map { GeoPoint(latitude: $0.0, longitude: $0.1) }
    }
}

public enum BuiltInCourses {
    public static func courses(for sport: Sport) -> [BuiltInCourse] { all.filter { $0.sport == sport } }

    public static let all: [BuiltInCourse] = cycling + running

    public static let cycling: [BuiltInCourse] = [
        BuiltInCourse("at.bike.grossglockner", "Grossglockner High Alpine Road", "Salzburg / Carinthia", .cycling,
                      "The classic Alpine climb: Bruck to the Fuscher Toerl and the Hochtor (2,500 m), down to Heiligenblut.",
                      [(47.2880, 12.8200), (47.1265, 12.8250), (47.0842, 12.8411), (47.0390, 12.8380)]),
        BuiltInCourse("at.bike.timmelsjoch", "Timmelsjoch from Soelden", "Tyrol / South Tyrol", .cycling,
                      "Long climb from the Oetztal over the Timmelsjoch (2,474 m), down to St. Leonhard in Passeier.",
                      [(46.9650, 11.0080), (46.9020, 11.0950), (46.8000, 11.2170)]),
        BuiltInCourse("at.bike.gerlos", "Gerlos Pass", "Tyrol / Salzburg", .cycling,
                      "From Zell am Ziller over the Gerlos Pass (1,507 m) down to Krimml and the waterfalls.",
                      [(47.2310, 11.8870), (47.2260, 12.0230), (47.2230, 12.1720)]),
        BuiltInCourse("at.bike.semmering", "Semmering Pass", "Lower Austria / Styria", .cycling,
                      "Gloggnitz up to the Semmering (about 980 m) and down to Muerzzuschlag, along the old railway.",
                      [(47.6730, 15.9400), (47.6320, 15.8280), (47.6070, 15.6790)]),
        BuiltInCourse("at.bike.gaisberg", "Gaisberg", "Salzburg", .cycling,
                      "Salzburg's own climb, from the city to the summit of the Gaisberg (1,287 m).",
                      [(47.8070, 13.0780), (47.8039, 13.1117)]),
        BuiltInCourse("at.bike.kahlenberg", "Kahlenberg and Leopoldsberg", "Vienna", .cycling,
                      "Vienna's hill: from Nussdorf up through the vineyards to the Kahlenberg and the Leopoldsberg.",
                      [(48.2580, 16.3680), (48.2810, 16.3330), (48.2820, 16.3430)]),
        BuiltInCourse("at.bike.woerthersee", "Woerthersee loop", "Carinthia", .cycling,
                      "Round the lake, about 50 km, mostly flat: Klagenfurt, Poertschach, Velden, Reifnitz and back.",
                      [(46.6160, 14.2640), (46.6350, 14.1600), (46.6210, 14.0390), (46.6030, 14.1600), (46.6160, 14.2640)]),
        BuiltInCourse("at.bike.ring", "Vienna Ringstrasse", "Vienna", .cycling,
                      "A lap of the Ring, about 5 km through the city: Opera, Hofburg, Parliament, Town Hall, University, Schwedenplatz.",
                      [(48.2030, 16.3690), (48.2060, 16.3640), (48.2080, 16.3590), (48.2108, 16.3590), (48.2130, 16.3600),
                       (48.2155, 16.3685), (48.2118, 16.3785), (48.2085, 16.3830), (48.2030, 16.3690)]),
        // The Spittal points are estimates around the town centre; Apple Maps routes between them.
        BuiltInCourse("at.bike.spittal", "Spittal an der Drau village ride", "Carinthia", .cycling,
                      "A short ride through the small town of Spittal: station, Porcia castle, the old town and the Drau, with houses on both sides.",
                      [(46.7943, 13.4945), (46.7999, 13.4889), (46.8040, 13.4800), (46.8000, 13.4960), (46.7943, 13.4945)]),
        BuiltInCourse("at.bike.wachau", "Danube Cycle Path, Wachau", "Lower Austria", .cycling,
                      "Flat and scenic: Melk, Spitz, Duernstein and Krems along the Danube.",
                      [(48.2270, 15.3330), (48.3930, 15.4150), (48.3950, 15.5190), (48.4100, 15.6100)])
    ]

    public static let running: [BuiltInCourse] = [
        BuiltInCourse("at.run.prater", "Prater Hauptallee", "Vienna", .running,
                      "The long straight avenue from the Praterstern to the Lusthaus and back, about 9 km on a flat path.",
                      [(48.2185, 16.3925), (48.2145, 16.4175), (48.2102, 16.4430), (48.2145, 16.4175), (48.2185, 16.3925)]),
        BuiltInCourse("at.run.ring", "Vienna Ringstrasse", "Vienna", .running,
                      "Round the old town on the Ring, about 5 km: Opera, Hofburg, Parliament, Town Hall, University, Schwedenplatz.",
                      [(48.2030, 16.3690), (48.2060, 16.3640), (48.2080, 16.3590), (48.2108, 16.3590), (48.2130, 16.3600),
                       (48.2155, 16.3685), (48.2118, 16.3785), (48.2085, 16.3830), (48.2030, 16.3690)]),
        BuiltInCourse("at.run.spittal", "Spittal an der Drau village loop", "Carinthia", .running,
                      "A small loop through the town of Spittal: station, Porcia castle, the old town and back.",
                      [(46.7943, 13.4945), (46.7999, 13.4889), (46.8040, 13.4800), (46.8000, 13.4960), (46.7943, 13.4945)]),
        BuiltInCourse("at.run.kahlenberg", "Nussdorf to Kahlenberg", "Vienna", .running,
                      "A steady climb through the vineyards to the Kahlenberg and on to the Leopoldsberg.",
                      [(48.2580, 16.3680), (48.2810, 16.3330), (48.2820, 16.3430)]),
        BuiltInCourse("at.run.schoenbrunn", "Schoenbrunn and Gloriette", "Vienna", .running,
                      "Through the palace gardens up to the Gloriette and back, a short hill with a good view.",
                      [(48.1855, 16.3125), (48.1795, 16.3045), (48.1855, 16.3125)]),
        BuiltInCourse("at.run.woerthersee", "Woerthersee promenade", "Carinthia", .running,
                      "Along the northern shore from the Klagenfurt lido to Krumpendorf and Poertschach, flat.",
                      [(46.6150, 14.2640), (46.6370, 14.2130), (46.6340, 14.1600)]),
        BuiltInCourse("at.run.wachau", "Duernstein to Krems", "Lower Austria", .running,
                      "Flat run along the Danube between the vineyards, from Duernstein to Krems.",
                      [(48.3950, 15.5190), (48.4110, 15.6020)]),
        // Trail runs. Apple Maps knows only part of the mountain paths, so these follow the paths and tracks it has;
        // import a GPX file for the exact line.
        BuiltInCourse("at.trail.gerlitzen", "Trail: Ossiach to the Gerlitzen", "Carinthia", .running,
                      "Trail run from the Ossiacher See up the Gerlitzen (about 1,900 m), more than 1,400 m of climbing.",
                      [(46.6670, 13.9980), (46.6877, 13.9156)]),
        BuiltInCourse("at.trail.pyramidenkogel", "Trail: Maria Woerth to the Pyramidenkogel", "Carinthia", .running,
                      "Wooded climb from the Woerthersee to the Pyramidenkogel tower (about 850 m), with a lake view at the top.",
                      [(46.6230, 14.1740), (46.5983, 14.1583)]),
        BuiltInCourse("at.trail.glockner", "Trail: Heiligenblut to Franz-Josefs-Hoehe", "Carinthia", .running,
                      "High-alpine climb from Heiligenblut towards the Pasterze glacier and the Grossglockner (2,400 m).",
                      [(47.0390, 12.8380), (47.0742, 12.7510)]),
        // The next three start and end points are estimates (bergfex and komoot could not be read for coordinates).
        BuiltInCourse("at.trail.dobratsch", "Trail: Heiligengeist to the Dobratsch", "Carinthia", .running,
                      "The Villach house mountain: a steep trail from Heiligengeist to the summit area (about 2,160 m).",
                      [(46.6130, 13.7480), (46.6020, 13.6850)]),
        BuiltInCourse("at.trail.weissensee", "Trail: Weissensee shore path", "Carinthia", .running,
                      "Mostly flat lakeside path from Techendorf along the Weissensee towards Naggl, about 9 km.",
                      [(46.7120, 13.2880), (46.7020, 13.3560)]),
        BuiltInCourse("at.trail.hochobir", "Trail: Bad Eisenkappel to the Hochobir", "Carinthia", .running,
                      "Long trail climb past the Eisenkappler Huette to the Hochobir (2,139 m), over 1,500 m of climbing.",
                      [(46.4720, 14.5950), (46.4960, 14.4890)])
    ]
}
