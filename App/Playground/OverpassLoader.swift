// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import ErgoLabKit

/// Fetches OpenStreetMap data from the public Overpass service, one window at a time, and keeps the answers on the disk
/// (a repeated ride needs no network). The public servers are meant for light use: one request per window, never in parallel.
actor OverpassLoader {
    static let shared = OverpassLoader()

    /// Public servers that need no key and that allow use from apps. The main server (overpass-api.de) is not used any more: its operators say it
    /// is "for use by the OSM community only" and discourage apps, so an app that is published must not send its riders there. The Europe server
    /// of dresel.systems (free, no key, up to 4 queries at a time per address, asks for a User-Agent that names the app) is used for European
    /// routes; private.coffee asks to be told before a large-scale use (see `Plans/release-rights-review.md`: before a wide release the map data
    /// should come from a server of our own).
    private static let europeServer = "https://ovp.dresel.systems/api/interpreter"
    private static let otherServers = ["https://overpass.private.coffee/api/interpreter", "https://overpass.kumi.systems/api/interpreter"]

    /// Names the app and where to find it, as the servers ask ("a User-Agent that identifies your app").
    static var userAgent: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        return "ErgoLab/\(version) (iOS app; https://github.com/c-brunner/ergolab)"
    }

    nonisolated static func servers(latitude: Double, longitude: Double) -> [String] {
        let europe = latitude > 34 && latitude < 72 && longitude > -25 && longitude < 45
        return (europe ? [europeServer] : []) + otherServers
    }

    /// A server that was busy or refused is left alone for a while (until this time), so the app does not hammer it.
    private var pausedUntil: [String: Date] = [:]

    private(set) var bytesDownloaded = 0
    private(set) var requests = 0
    private(set) var cacheHits = 0
    private(set) var failures = 0
    private(set) var lastFailure: String?
    private let directory: URL

    init() {
        directory = LiveDataCache.folder("osm")
        Task.detached(priority: .utility) { LiveDataCache.trim() }
    }

    struct Stats: Sendable {
        var bytesDownloaded: Int
        var requests: Int
        var cacheHits: Int
        var failures: Int
        var lastFailure: String?
    }

    func stats() -> Stats {
        Stats(bytesDownloaded: bytesDownloaded, requests: requests, cacheHits: cacheHits, failures: failures, lastFailure: lastFailure)
    }

    func clearCache() {
        LiveDataCache.clear()
    }

    /// The land cover answer for a window (light: a few MB for 4 km): from the cache or the network; `nil` when it cannot be had now.
    func load(key: String, south: Double, west: Double, north: Double, east: Double) async -> Data? {
        if let data = cached(key) { return data }
        let query = OverpassQuery.query(south: south, west: west, north: north, east: east, withBuildings: false)
        return await fetch(key: key, query: query, latitude: (south + north) / 2, longitude: (west + east) / 2)
    }

    /// The other roads (every usual class) within 1.5 km of a window of the route.
    func loadRoads(key: String, corridor: [GeoPoint]) async -> Data? {
        if let data = cached(key) { return data }
        return await fetch(key: key, query: OverpassQuery.roadQuery(corridor: corridor), latitude: corridor.first?.latitude ?? 0, longitude: corridor.first?.longitude ?? 0)
    }

    /// The stairs near a 20 km piece of the route.
    func loadStairs(key: String, corridor: [GeoPoint]) async -> Data? {
        if let data = cached(key) { return data }
        return await fetch(key: key, query: OverpassQuery.stairQuery(corridor: corridor), latitude: corridor.first?.latitude ?? 0, longitude: corridor.first?.longitude ?? 0)
    }

    func prefetchStairs(key: String, corridor: [GeoPoint]) async -> Bool {
        if hasCached(key) { return true }
        return await loadStairs(key: key, corridor: corridor) != nil
    }

    /// The paths, tracks and streets of an area for the course builder's trail routing (kept in the same disk cache).
    func loadTrails(key: String, query: String, latitude: Double, longitude: Double) async -> Data? {
        if let data = cached(key) { return data }
        return await fetch(key: key, query: query, latitude: latitude, longitude: longitude)
    }

    /// Puts the roads answer of a window into the disk cache without reading it.
    func prefetchRoads(key: String, corridor: [GeoPoint]) async -> Bool {
        if hasCached(key) { return true }
        return await loadRoads(key: key, corridor: corridor) != nil
    }

    /// The answer for the details (buildings, trees, streets, railways) along a short piece of the route.
    func loadDetails(key: String, corridor: [GeoPoint]) async -> Data? {
        if let data = cached(key) { return data }
        return await fetch(key: key, query: OverpassQuery.detailQuery(corridor: corridor), latitude: corridor.first?.latitude ?? 0, longitude: corridor.first?.longitude ?? 0)
    }

    /// Puts the land cover answer of a window into the disk cache without reading it: `true` when it is there now.
    func prefetch(key: String, south: Double, west: Double, north: Double, east: Double) async -> Bool {
        if hasCached(key) { return true }
        return await load(key: key, south: south, west: west, north: north, east: east) != nil
    }

    /// The same for the details of a piece of the route.
    func prefetchDetails(key: String, corridor: [GeoPoint]) async -> Bool {
        if hasCached(key) { return true }
        return await loadDetails(key: key, corridor: corridor) != nil
    }

    /// A complete answer is on the disk (only the end of the file is read, and the file counts as used for the cache's order).
    private func hasCached(_ key: String) -> Bool {
        let file = directory.appendingPathComponent("\(key).json")
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > 20 else { return false }
        try? handle.seek(toOffset: size > 64 ? size - 64 : 0)
        guard let tail = try? handle.readToEnd(), CachePolicy.looksComplete(tail) else { return false }
        LiveDataCache.touch(file)
        return true
    }

    private func cached(_ key: String) -> Data? {
        let file = directory.appendingPathComponent("\(key).json")
        // Answers are checked when they are written; on reading a quick look at the end is enough (parsing a few MB twice took seconds).
        guard let data = try? Data(contentsOf: file), CachePolicy.looksComplete(data) else { return nil }
        LiveDataCache.touch(file)
        cacheHits += 1
        return data
    }

    private func fetch(key: String, query: String, latitude: Double, longitude: Double) async -> Data? {
        let file = directory.appendingPathComponent("\(key).json")
        let body = "data=" + (query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
        // Two rounds over the servers: a busy one ("502 Bad Gateway", 429, 503, 504) often answers a few seconds later.
        var reasons: [String] = []
        defer { if !reasons.isEmpty { lastFailure = "OSM \(key): " + reasons.joined(separator: "; ") } }
        for round in 0..<2 {
            var anyBusy = false
            for server in Self.servers(latitude: latitude, longitude: longitude) {
                guard let url = URL(string: server) else { continue }
                if let until = pausedUntil[server], until > Date() {
                    if round == 0 { reasons.append("\(url.host ?? server) paused for \(Int(until.timeIntervalSinceNow)) s") }
                    continue
                }
                var request = URLRequest(url: url, timeoutInterval: 100)
                request.httpMethod = "POST"
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
                request.httpBody = Data(body.utf8)
                requests += 1
                do {
                    let (data, response) = try await URLSession.shared.data(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200, Self.isAnswer(data) else {
                        failures += 1
                        reasons.append("\(url.host ?? server) HTTP \(status), \(data.count / 1000) kB" + ((Self.remark(data) ?? Self.snippet(data)).map { " – " + $0 } ?? ""))
                        if Self.busyStatuses.contains(status) { anyBusy = true }
                        // Too many requests: leave this server alone for ten minutes; busy or an error page: two minutes.
                        pausedUntil[server] = Date().addingTimeInterval(status == 429 ? 600 : 120)
                        continue
                    }
                    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try? data.write(to: file, options: .atomic)
                    bytesDownloaded += data.count
                    LiveDataCache.noteWrite(bytes: data.count)
                    lastFailure = nil
                    reasons = []
                    return data
                } catch {
                    failures += 1
                    reasons.append("\(url.host ?? server) \(error.localizedDescription)")
                }
            }
            guard round == 0, anyBusy else { break }
            try? await Task.sleep(for: .seconds(4))
        }
        return nil
    }

    /// Answers that mean "busy, try again".
    nonisolated static let busyStatuses: Set<Int> = [429, 502, 503, 504]

    /// The remark of a server that gave up ("runtime error: Query timed out ..."), shortened.
    nonisolated static func remark(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let text = object["remark"] as? String else { return nil }
        return String(text.prefix(90))
    }

    /// The start of an answer that is not JSON with elements (an HTML error page, an empty list), on one line.
    nonisolated static func snippet(_ data: Data) -> String? {
        guard !data.isEmpty else { return "empty answer" }
        // An error page is HTML: show its text, not the markup.
        var text = String(decoding: data.prefix(1500), as: UTF8.self)
        text = text.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
        text = text.split(whereSeparator: { $0.isNewline || $0 == " " }).joined(separator: " ")
        return String(text.prefix(110))
    }

    /// A complete answer: JSON with an `elements` list and no error remark (a busy server answers with a remark).
    nonisolated static func isAnswer(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["elements"] != nil else { return false }
        if let remark = object["remark"] as? String, remark.lowercased().contains("error") { return false }
        return true
    }
}
