// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import MapKit
import ErgoLabKit

extension GeoPoint {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    init(_ coordinate: CLLocationCoordinate2D) { self.init(latitude: coordinate.latitude, longitude: coordinate.longitude) }
}

extension Array where Element == GeoPoint {
    var coordinates: [CLLocationCoordinate2D] { map(\.coordinate) }
}

extension Array where Element == CLLocationCoordinate2D {
    /// The map area that shows all of the coordinates with some room around them.
    func mapRect(padding: Double = 0.15) -> MKMapRect? {
        guard !isEmpty else { return nil }
        let points = map(MKMapPoint.init)
        let minX = points.map(\.x).min() ?? 0, maxX = points.map(\.x).max() ?? 0
        let minY = points.map(\.y).min() ?? 0, maxY = points.map(\.y).max() ?? 0
        let width = Swift.max(maxX - minX, 500), height = Swift.max(maxY - minY, 500)      // never zoom in closer than about 500 map points
        return MKMapRect(x: minX - width * padding, y: minY - height * padding,
                         width: width * (1 + 2 * padding), height: height * (1 + 2 * padding))
    }
}

/// Distances and heights in the units of the rider's region.
enum CourseFormat {
    private static var metric: Bool { Locale.current.measurementSystem == .metric }

    static func distance(_ meters: Double) -> String {
        metric ? String(format: "%.2f km", meters / 1000) : String(format: "%.2f mi", meters / 1609.344)
    }
    static func height(_ meters: Double) -> String {
        metric ? String(format: "%.0f m", meters) : String(format: "%.0f ft", meters * 3.28084)
    }
}

/// Looks up the height of every point of a route (Open-Meteo, no key needed). Needs a network connection.
enum CourseElevationService {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// Heights already looked up, by position (five decimals, about one metre), kept in the caches folder so that saving
    /// or editing the same route again costs no calls against the free limits.
    private static var cacheURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("elevations.json")
    }
    private static func key(_ p: GeoPoint, _ settings: ElevationSettings) -> String { String(format: "%@|%.5f,%.5f", settings.cacheTag, p.latitude, p.longitude) }
    private static func loadCache() -> [String: Double] {
        (try? JSONDecoder().decode([String: Double].self, from: Data(contentsOf: cacheURL))) ?? [:]
    }
    private static func saveCache(_ cache: [String: Double]) {
        // Keep the file bounded: when it grows past 20,000 entries it starts over.
        guard cache.count <= 20_000, let data = try? JSONEncoder().encode(cache) else { try? FileManager.default.removeItem(at: cacheURL); return }
        try? data.write(to: cacheURL, options: .atomic)
    }

    /// One request. The free service answers 429 when a limit is reached: the minute limit clears quickly, so the call
    /// is repeated a few times after a pause; the hourly and daily limits are reported as such.
    private static func fetch(_ url: URL) async throws -> Data {
        var waits: [UInt64] = [15, 30, 45]
        while true {
            let (data, response) = try await URLSession.shared.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { return data }
            if status == 429 {
                if let seconds = waits.first {
                    waits.removeFirst()
                    try await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                    continue
                }
                throw Failure(errorDescription: "The elevation service is at its limit (the free Open-Meteo service allows 600 points a minute, 5,000 an hour and 10,000 a day, each point of a route counts; Open Topo Data allows 1,000 requests of 100 points a day). Wait a while and try again, use fewer points, or choose another service in Courses > Elevation settings; heights already looked up are kept.")
            }
            let reason = String(data: data, encoding: .utf8).flatMap { $0.count < 200 ? $0 : nil } ?? ""
            throw Failure(errorDescription: "The elevation service answered with an error (HTTP \(status)). \(reason)")
        }
    }

    /// One test point (the Hochtor pass, about 2,500 m) to check an address and key; returns the height.
    static func test(settings: ElevationSettings, apiKey: String?) async throws -> Double {
        let point = GeoPoint(latitude: 47.0842, longitude: 12.8411)
        guard let url = ElevationLookup.requests(for: [point], settings: settings, apiKey: apiKey).first else {
            throw Failure(errorDescription: "The address is not a valid https address.")
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure(errorDescription: "The service answered with HTTP \(status).") }
        guard let height = ElevationLookup.parse(data)?.first else { throw Failure(errorDescription: "The answer is not in the Open-Meteo format.") }
        return height
    }

    static func addElevations(to route: [GeoPoint]) async throws -> [GeoPoint] {
        let settings = ElevationSettings.load(from: UserDefaults.standard.data(forKey: ElevationSettings.storageKey))
        let apiKey = SecretStore.read(account: SecretStore.elevationKey)
        guard settings.endpoint != nil else { throw Failure(errorDescription: "The elevation service address is not valid. Check Courses > Elevation settings.") }
        if settings.needsKey, apiKey?.isEmpty != false { throw Failure(errorDescription: "No API key is set. Enter it in Courses > Elevation settings.") }
        var samples = ElevationLookup.samplePoints(for: route, settings: settings)
        var cache = loadCache()
        let missing = samples.filter { cache[key($0, settings)] == nil }
        // Ask only about what is not known yet; what was fetched is kept even when a later request fails.
        var asked = 0
        for chunkStart in stride(from: 0, to: missing.count, by: ElevationLookup.maxPointsPerRequest) {
            if asked > 0, settings.secondsBetweenRequests > 0 {
                try await Task.sleep(nanoseconds: UInt64(settings.secondsBetweenRequests * 1_000_000_000))
            }
            let chunk = Array(missing[chunkStart..<min(chunkStart + ElevationLookup.maxPointsPerRequest, missing.count)])
            guard let url = ElevationLookup.requests(for: chunk, settings: settings, apiKey: apiKey).first else { continue }
            do {
                let data = try await fetch(url)
                guard let heights = ElevationLookup.parse(data), heights.count == chunk.count else {
                    throw Failure(errorDescription: "The elevation service sent an unexpected answer. With Open Topo Data the dataset may not cover this area: try another one in Courses > Elevation settings.")
                }
                for (point, height) in zip(chunk, heights) { cache[key(point, settings)] = height }
                asked += chunk.count
            } catch {
                saveCache(cache)
                throw error
            }
        }
        if asked > 0 { saveCache(cache) }
        samples = samples.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude, elevation: cache[key($0, settings)]) }
        return ElevationLookup.withElevations(route: route, samples: samples)
    }
}

/// How the course builder finds the way between two tapped points.
enum RoutingPreference: String, CaseIterable, Identifiable {
    /// Paths, trails and tracks from OpenStreetMap (own router); Apple Maps where nothing is found.
    case trails
    /// Apple Maps directions: streets, and the paths it knows.
    case streets

    var id: String { rawValue }
    var title: String { self == .trails ? "Trails & paths" : "Streets (Apple Maps)" }

    private static func storageKey(_ sport: Sport) -> String { "courseRouting.\(sport.rawValue)" }

    /// The last choice for a sport; running starts with trails, cycling with streets.
    static func stored(for sport: Sport) -> RoutingPreference {
        UserDefaults.standard.string(forKey: storageKey(sport)).flatMap(RoutingPreference.init) ?? (sport == .running ? .trails : .streets)
    }

    func store(for sport: Sport) { UserDefaults.standard.set(rawValue, forKey: Self.storageKey(sport)) }
}

/// A leg of the course and how it was found.
struct RoutedLeg {
    var coordinates: [CLLocationCoordinate2D]
    /// Found on the OpenStreetMap network (not Apple Maps).
    var usedTrails: Bool
}

/// Routing on the paths of OpenStreetMap: reads the ways of the area (cached on the disk), keeps the network of the last areas in memory.
actor TrailRouting {
    static let shared = TrailRouting()
    private var graphs: [String: TrailGraph] = [:]
    private var order: [String] = []

    func route(from: GeoPoint, to: GeoPoint, sport: Sport) async -> [GeoPoint]? {
        guard let box = TrailQuery.box(from: from, to: to) else { return nil }
        let profile = TrailProfile(sport: sport)
        let key = TrailQuery.key(box) + "-" + profile.rawValue
        if graphs[key] == nil {
            guard let data = await OverpassLoader.shared.loadTrails(key: TrailQuery.key(box), query: TrailQuery.query(box),
                                                                      latitude: (box.south + box.north) / 2, longitude: (box.west + box.east) / 2) else { return nil }
            let graph = await Task.detached(priority: .userInitiated) { TrailGraph(ways: TrailQuery.parse(data), profile: profile) }.value
            graphs[key] = graph
            order.append(key)
            if order.count > 4 { graphs[order.removeFirst()] = nil }
        }
        guard let graph = graphs[key] else { return nil }
        return await Task.detached(priority: .userInitiated) { graph.route(from: from, to: to) }.value
    }
}

/// Directions between two points. With `.trails` the paths of OpenStreetMap are tried first (running prefers trails and footpaths, cycling
/// cycleways and tracks), Apple Maps follows if nothing is found; Apple Maps gives cycling directions for a bike course (walking if no cycling
/// route exists) and walking directions for a run.
enum CourseRouting {
    static func routeLeg(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, sport: Sport, preference: RoutingPreference) async -> RoutedLeg? {
        if preference == .trails,
           let line = await TrailRouting.shared.route(from: GeoPoint(from), to: GeoPoint(to), sport: sport) {
            return RoutedLeg(coordinates: line.coordinates, usedTrails: true)
        }
        guard let coordinates = await appleRoute(from: from, to: to, sport: sport) else { return nil }
        return RoutedLeg(coordinates: coordinates, usedTrails: false)
    }

    /// Apple Maps only (the built-in courses).
    static func route(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, sport: Sport) async -> [CLLocationCoordinate2D]? {
        await appleRoute(from: from, to: to, sport: sport)
    }

    private static func appleRoute(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D, sport: Sport) async -> [CLLocationCoordinate2D]? {
        let types: [MKDirectionsTransportType] = sport == .running ? [.walking] : [.cycling, .walking]
        for type in types {
            let request = MKDirections.Request()
            request.source = MKMapItem(location: CLLocation(latitude: from.latitude, longitude: from.longitude), address: nil)
            request.destination = MKMapItem(location: CLLocation(latitude: to.latitude, longitude: to.longitude), address: nil)
            request.transportType = type
            request.requestsAlternateRoutes = false
            guard let response = try? await MKDirections(request: request).calculate(), let polyline = response.routes.first?.polyline,
                  polyline.pointCount >= 2 else { continue }
            var coordinates = [CLLocationCoordinate2D](repeating: CLLocationCoordinate2D(), count: polyline.pointCount)
            polyline.getCoordinates(&coordinates, range: NSRange(location: 0, length: polyline.pointCount))
            return coordinates
        }
        return nil
    }
}

/// Turns a built-in course (waypoints) into a full route: directions between the waypoints, then the heights.
enum BuiltInCourseResolver {
    struct Failure: LocalizedError { let errorDescription: String? }

    /// `withElevation: false` skips the height lookup (the live view playground takes its heights from terrain tiles).
    static func build(_ course: BuiltInCourse, withElevation: Bool = true) async throws -> (points: [GeoPoint], legStarts: [Int]) {
        var points: [GeoPoint] = []
        var starts: [Int] = []
        for (from, to) in zip(course.waypoints, course.waypoints.dropFirst()) {
            // Runs follow the trails and paths of OpenStreetMap where there are any (Apple Maps where not); rides follow Apple Maps.
            guard let leg = await CourseRouting.routeLeg(from: from.coordinate, to: to.coordinate, sport: course.sport,
                                                         preference: course.sport == .running ? .trails : .streets) else {
                throw Failure(errorDescription: "No route was found for part of \(course.title). Check the connection and try again.")
            }
            let legPoints = leg.coordinates.map(GeoPoint.init)
            if points.isEmpty { points = legPoints } else { starts.append(points.count); points += legPoints.dropFirst() }
        }
        if withElevation { points = try await CourseElevationService.addElevations(to: points) }
        return (points, starts)
    }
}

/// A small Keychain store for secrets (the elevation API key), so they are not kept in UserDefaults or in the backups of files.
enum SecretStore {
    static let elevationKey = "elevationAPIKey"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "ErgoLab", kSecAttrAccount as String: account]
    }

    static func read(account: String) -> String? {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ value: String, account: String) {
        SecItemDelete(query(account) as CFDictionary)
        guard !value.isEmpty else { return }
        var item = query(account)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}
