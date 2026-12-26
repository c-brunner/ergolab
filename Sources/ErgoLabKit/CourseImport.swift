// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Reads a route from a GPX file (tracks and routes) and builds and reads the requests of the elevation lookup.
public enum GpxDecoder {
    public struct Route: Equatable, Sendable {
        public var name: String?
        public var points: [GeoPoint]
    }

    /// The first track (or, failing that, route) of the file. `nil` when it has fewer than two points.
    public static func decode(_ data: Data) -> Route? {
        let collector = Collector()
        let parser = XMLParser(data: data)
        parser.delegate = collector
        guard parser.parse() else { return nil }
        let points = collector.trackPoints.count >= 2 ? collector.trackPoints : collector.routePoints
        guard points.count >= 2 else { return nil }
        return Route(name: collector.name, points: points)
    }

    private final class Collector: NSObject, XMLParserDelegate {
        var trackPoints: [GeoPoint] = []
        var routePoints: [GeoPoint] = []
        var name: String?
        private var text = ""
        private var current: GeoPoint?
        private var inTrackPoint = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            text = ""
            switch name {
            case "trkpt", "rtept":
                inTrackPoint = name == "trkpt"
                if let lat = attributeDict["lat"].flatMap(Double.init), let lon = attributeDict["lon"].flatMap(Double.init) {
                    current = GeoPoint(latitude: lat, longitude: lon)
                } else { current = nil }
            default: break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "ele": current?.elevation = Double(value)
            case "name": if self.name == nil, current == nil, !value.isEmpty { self.name = value }
            case "trkpt":
                if let point = current { trackPoints.append(point) }
                current = nil
            case "rtept":
                if let point = current { routePoints.append(point) }
                current = nil
            default: break
            }
        }
    }
}

/// How heights are looked up (Courses > gear). The service must speak the Open-Meteo elevation format: the request has
/// `latitude=a,b,c&longitude=x,y,z` and the answer is `{"elevation":[..]}`. The API key is not part of this value: it is a
/// secret and lives in the Keychain (`SecretStore` in the app).
public struct ElevationSettings: StoredSettings, Equatable, Sendable {
    public enum Service: String, Codable, CaseIterable, Sendable {
        /// The free public service (no key, non-commercial use, 600 points a minute, 5,000 an hour, 10,000 a day).
        case openMeteoFree
        /// Open-Meteo's paid plan: the same API on `customer-api.open-meteo.com` with an `apikey` parameter.
        case openMeteoKey
        /// The public Open Topo Data API (no key): 100 points per request, one request a second, 1,000 requests a day.
        /// Its own request and answer format; the dataset is chosen in `dataset`.
        case openTopoData
        /// Any service or own server with the same request and answer format (for example a self-hosted Open-Meteo).
        case custom
    }

    public static let storageKey = "elevationSettings"
    public static let freeEndpoint = "https://api.open-meteo.com/v1/elevation"
    public static let paidEndpoint = "https://customer-api.open-meteo.com/v1/elevation"
    public static let openTopoDataBase = "https://api.opentopodata.org/v1/"
    public static let spacingRange: ClosedRange<Double> = 50...500
    public static let maxPointsRange: ClosedRange<Int> = 50...1000

    /// The datasets of the public Open Topo Data API that make sense here.
    public enum Dataset: String, Codable, CaseIterable, Sendable {
        /// 25 m, Europe: the sharpest choice for Austria.
        case eudem25m
        /// About 30 m, worldwide.
        case mapzen
        case aster30m
        /// About 30 m, between 60 degrees south and 60 north.
        case srtm30m

        public var title: String {
            switch self {
            case .eudem25m: "EU-DEM 25 m (Europe)"
            case .mapzen: "Mapzen 30 m (worldwide)"
            case .aster30m: "ASTER 30 m (worldwide)"
            case .srtm30m: "SRTM 30 m (60°S to 60°N)"
            }
        }
    }

    public var service: Service = .openMeteoFree
    public var dataset: Dataset = .eudem25m
    /// Only for `.custom`: the full URL of the elevation endpoint (https).
    public var customURL: String = ""
    /// Distance between looked-up points in metres, and the most points one route may use. Every point is one call
    /// against a service's limits; the heights between points are interpolated.
    public var spacingMeters: Double = 150
    public var maxPoints: Int = 300

    public init() {}

    public var needsKey: Bool { service == .openMeteoKey }

    /// Seconds to wait between two requests (the public Open Topo Data API allows one a second).
    public var secondsBetweenRequests: Double { service == .openTopoData ? 1.1 : 0 }

    /// Tells cached heights of different sources apart (the same place has different heights in different datasets).
    public var cacheTag: String { service == .openTopoData ? "otd-\(dataset.rawValue)" : service == .custom ? "custom-\(customURL)" : "om" }

    /// The endpoint in use, `nil` when a custom one is missing or not an https URL.
    public var endpoint: String? {
        switch service {
        case .openMeteoFree: return Self.freeEndpoint
        case .openMeteoKey: return Self.paidEndpoint
        case .openTopoData: return Self.openTopoDataBase + dataset.rawValue
        case .custom:
            let text = customURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: text), url.scheme == "https", url.host != nil else { return nil }
            return text
        }
    }

    public var normalized: ElevationSettings {
        var s = self
        s.spacingMeters = min(max(spacingMeters, Self.spacingRange.lowerBound), Self.spacingRange.upperBound)
        s.maxPoints = min(max(maxPoints, Self.maxPointsRange.lowerBound), Self.maxPointsRange.upperBound)
        s.customURL = customURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return s
    }

    private enum CodingKeys: String, CodingKey { case service, dataset, customURL, spacingMeters, maxPoints }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ElevationSettings()
        service = try c.decodeIfPresent(Service.self, forKey: .service) ?? d.service
        dataset = try c.decodeIfPresent(Dataset.self, forKey: .dataset) ?? d.dataset
        customURL = try c.decodeIfPresent(String.self, forKey: .customURL) ?? d.customURL
        spacingMeters = try c.decodeIfPresent(Double.self, forKey: .spacingMeters) ?? d.spacingMeters
        maxPoints = try c.decodeIfPresent(Int.self, forKey: .maxPoints) ?? d.maxPoints
    }
}

/// Elevation lookup through the Open-Meteo elevation service (no key; at most 100 points per request, every point counts as a call against the free limits).
/// The app does the networking; this type builds the URLs and reads the answers so both can be tested.
public enum ElevationLookup {
    public static let maxPointsPerRequest = 100
    public static let endpoint = "https://api.open-meteo.com/v1/elevation"

    /// Points to ask about: the route resampled so that the number of lookups stays small. The free service counts every
    /// point as one call (600 per minute, 5,000 per hour, 10,000 per day), so this is every 150 m but never more than
    /// about 300 points: the heights between are interpolated, which is enough for grades.
    public static func samplePoints(for points: [GeoPoint], settings: ElevationSettings = ElevationSettings()) -> [GeoPoint] {
        let total = CourseMath.totalDistance(points)
        let spacing = max(settings.spacingMeters, total / Double(settings.maxPoints))
        return CourseMath.resample(points.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }, spacing: spacing)
    }

    /// The route with a height at every point, interpolated by distance along the route from the looked-up `samples`
    /// (which lie on the same route). The route keeps its own shape; only the heights are added.
    public static func withElevations(route: [GeoPoint], samples: [GeoPoint]) -> [GeoPoint] {
        guard samples.count >= 2, samples.allSatisfy({ $0.elevation != nil }), route.count >= 2 else { return route }
        var sampleAt: [Double] = [0]
        for (a, b) in zip(samples, samples.dropFirst()) { sampleAt.append(sampleAt[sampleAt.count - 1] + CourseMath.distance(a, b)) }
        let routeLength = CourseMath.totalDistance(route), sampleLength = sampleAt[sampleAt.count - 1]
        let scale = routeLength > 0 ? sampleLength / routeLength : 1      // the samples are a resampled copy: lengths differ slightly
        var along = 0.0, cursor = 0
        return route.enumerated().map { index, point in
            if index > 0 { along += CourseMath.distance(route[index - 1], point) }
            let target = along * scale
            while cursor < sampleAt.count - 2, sampleAt[cursor + 1] < target { cursor += 1 }
            let span = sampleAt[cursor + 1] - sampleAt[cursor]
            let t = span > 0 ? min(max((target - sampleAt[cursor]) / span, 0), 1) : 0
            let low = samples[cursor].elevation ?? 0, high = samples[cursor + 1].elevation ?? 0
            return GeoPoint(latitude: point.latitude, longitude: point.longitude, elevation: low + (high - low) * t)
        }
    }

    public static func requests(for points: [GeoPoint], settings: ElevationSettings = ElevationSettings(), apiKey: String? = nil) -> [URL] {
        stride(from: 0, to: points.count, by: maxPointsPerRequest).compactMap { start in
            let chunk = points[start..<min(start + maxPointsPerRequest, points.count)]
            guard let base = settings.endpoint else { return nil }
            var components = URLComponents(string: base)
            var items: [URLQueryItem]
            if settings.service == .openTopoData {
                items = [URLQueryItem(name: "locations", value: chunk.map { String(format: "%.5f,%.5f", $0.latitude, $0.longitude) }.joined(separator: "|"))]
            } else {
                items = [
                    URLQueryItem(name: "latitude", value: chunk.map { String(format: "%.5f", $0.latitude) }.joined(separator: ",")),
                    URLQueryItem(name: "longitude", value: chunk.map { String(format: "%.5f", $0.longitude) }.joined(separator: ","))
                ]
            }
            if settings.needsKey, let apiKey, !apiKey.isEmpty { items.append(URLQueryItem(name: "apikey", value: apiKey)) }
            components?.queryItems = items
            return components?.url
        }
    }

    /// The heights of one answer: `{"elevation":[38.0,35.0]}` (Open-Meteo) or
    /// `{"results":[{"elevation":38.0},...]}` (Open Topo Data; a place outside the dataset has `null`, which fails).
    public static func parse(_ data: Data) -> [Double]? {
        struct Answer: Decodable {
            struct Result: Decodable { var elevation: Double? }
            var elevation: [Double]?
            var results: [Result]?
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { return nil }
        if let heights = answer.elevation { return heights }
        if let results = answer.results {
            let heights = results.compactMap(\.elevation)
            return heights.count == results.count ? heights : nil
        }
        return nil
    }

    /// `points` with the heights of the answers (in request order) filled in; `nil` when the counts do not match.
    public static func apply(answers: [Data], to points: [GeoPoint]) -> [GeoPoint]? {
        var heights: [Double] = []
        for answer in answers {
            guard let part = parse(answer) else { return nil }
            heights += part
        }
        guard heights.count == points.count else { return nil }
        return zip(points, heights).map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude, elevation: $1) }
    }
}
