// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// What is read from a ride recorded elsewhere (Garmin, Strava, ...): when and how much power, per record.
public struct ActivityData: Equatable, Sendable {
    public struct Point: Equatable, Sendable {
        /// Seconds since 1970 (UTC).
        public var time: TimeInterval
        public var power: Int?
        /// Metres per second.
        public var speed: Double?
        /// Metres above sea level (barometric or GPS).
        public var altitude: Double?
        /// Cumulative metres.
        public var distance: Double?
        public init(time: TimeInterval, power: Int?, speed: Double? = nil, altitude: Double? = nil, distance: Double? = nil) {
            self.time = time; self.power = power; self.speed = speed; self.altitude = altitude; self.distance = distance
        }
    }

    public var points: [Point]
    /// Running or cycling when the file says so (FIT session sport, TCX `Activity Sport`); `nil` when unknown.
    public var sport: Sport?
    public init(points: [Point], sport: Sport? = nil) { self.points = points; self.sport = sport }

    public var hasSpeed: Bool { points.contains { ($0.speed ?? 0) > 0 || $0.distance != nil } }
    public var hasAltitude: Bool { points.contains { $0.altitude != nil } }

    /// A run (or walk) rather than a ride: the file says so, or it has speed or distance but no power.
    public var isRun: Bool { sport == .running || (sport == nil && !hasPower && hasSpeed) }

    public var start: Date? { points.first.map { Date(timeIntervalSince1970: $0.time) } }
    public var hasPower: Bool { points.contains { ($0.power ?? 0) > 0 } }

    /// One power value per second of riding. Short gaps between records repeat the last value; longer ones
    /// (the clock kept running while the rider was stopped, auto-pause) are dropped so the result is moving time.
    /// Records without power count as 0 W (coasting).
    public func powerPerSecond(maxGap: TimeInterval = 5) -> [Double] {
        let pts = points.sorted { $0.time < $1.time }
        var out: [Double] = []
        for (i, p) in pts.enumerated() {
            let value = Double(max(p.power ?? 0, 0))
            let gap = i + 1 < pts.count ? pts[i + 1].time - p.time : 1
            let seconds = gap <= maxGap ? Int(gap.rounded()) : 1
            if seconds > 0 { out.append(contentsOf: repeatElement(value, count: seconds)) }
        }
        return out
    }
}

public enum RideImportError: Error, Equatable, LocalizedError, Sendable {
    case notRecognised, truncated, noRecords, noPower, noSpeed, tooShort
    public var errorDescription: String? {
        switch self {
        case .notRecognised: "This file is not a FIT or TCX activity."
        case .truncated: "The file is damaged or incomplete."
        case .noRecords: "The file contains no ride data."
        case .noPower: "This ride has no power data, so it cannot become a power workout."
        case .noSpeed: "This activity has no speed or distance data, so it cannot become a running workout."
        case .tooShort: "This ride is too short to make a workout."
        }
    }
}

// MARK: - FIT

/// Reads the records (time and power) of a FIT activity file, as exported by Garmin Connect and Strava
/// ("Export Original"). Handles little and big endian definitions, compressed timestamps and developer fields.
public enum FitDecoder {
    private static let fitEpoch: TimeInterval = 631_065_600       // 1989-12-31 00:00:00 UTC in Unix time

    private struct Definition {
        var bigEndian: Bool
        var global: Int
        var fields: [(number: Int, size: Int)]
        var developerSize: Int
        var size: Int { fields.reduce(0) { $0 + $1.size } + developerSize }
    }

    public static func decode(_ data: Data) throws -> ActivityData {
        let b = [UInt8](data)
        guard b.count >= 12, b[8] == 0x2E, b[9] == 0x46, b[10] == 0x49, b[11] == 0x54 else {      // ".FIT"
            throw RideImportError.notRecognised
        }
        let headerSize = Int(b[0])
        guard headerSize >= 12, b.count >= headerSize else { throw RideImportError.truncated }
        let dataSize = Int(uint(b, 4, 4, big: false))
        var pos = headerSize
        let end = min(headerSize + dataSize, b.count)

        var definitions: [Int: Definition] = [:]
        var lastTimestamp: UInt32 = 0
        var points: [ActivityData.Point] = []
        var sportCode: Int?

        /// Reads one data message with `def` starting at `start`.
        func readData(_ def: Definition, at start: Int, compressedTimestamp: UInt32?) {
            var timestamp: UInt32? = compressedTimestamp
            var power: Int?
            var speed: Double?, enhancedSpeed: Double?
            var altitude: Double?, enhancedAltitude: Double?
            var distance: Double?
            var offset = start
            for f in def.fields {
                if f.number == 253, f.size == 4 {
                    timestamp = UInt32(uint(b, offset, 4, big: def.bigEndian))
                } else if def.global == 20, f.number == 7, f.size == 2 {
                    let v = uint(b, offset, 2, big: def.bigEndian)
                    power = v == 0xFFFF ? nil : Int(v)
                } else if def.global == 20, f.number == 6, f.size == 2 {            // speed, 0.001 m/s
                    let v = uint(b, offset, 2, big: def.bigEndian)
                    speed = v == 0xFFFF ? nil : Double(v) / 1000
                } else if def.global == 20, f.number == 73, f.size == 4 {           // enhanced speed, 0.001 m/s
                    let v = uint(b, offset, 4, big: def.bigEndian)
                    enhancedSpeed = v == 0xFFFF_FFFF ? nil : Double(v) / 1000
                } else if def.global == 20, f.number == 2, f.size == 2 {            // altitude, scale 5, offset 500 m
                    let v = uint(b, offset, 2, big: def.bigEndian)
                    altitude = v == 0xFFFF ? nil : Double(v) / 5 - 500
                } else if def.global == 20, f.number == 78, f.size == 4 {           // enhanced altitude
                    let v = uint(b, offset, 4, big: def.bigEndian)
                    enhancedAltitude = v == 0xFFFF_FFFF ? nil : Double(v) / 5 - 500
                } else if def.global == 20, f.number == 5, f.size == 4 {            // distance, 0.01 m
                    let v = uint(b, offset, 4, big: def.bigEndian)
                    distance = v == 0xFFFF_FFFF ? nil : Double(v) / 100
                } else if def.global == 18, f.number == 5, f.size == 1 {            // session sport
                    sportCode = Int(b[offset])
                }
                offset += f.size
            }
            if let t = timestamp { lastTimestamp = t }
            if def.global == 20, let t = timestamp, t > 0 {
                points.append(.init(time: fitEpoch + TimeInterval(t), power: power,
                                    speed: enhancedSpeed ?? speed, altitude: enhancedAltitude ?? altitude, distance: distance))
            }
        }

        while pos < end {
            let header = b[pos]
            pos += 1
            if header & 0x80 != 0 {                                    // compressed timestamp header
                let local = Int((header >> 5) & 0x03)
                let offset = UInt32(header & 0x1F)
                guard let def = definitions[local], pos + def.size <= end else { throw RideImportError.truncated }
                var t = (lastTimestamp & ~0x1F) + offset
                if offset < (lastTimestamp & 0x1F) { t += 32 }
                readData(def, at: pos, compressedTimestamp: t)
                pos += def.size
            } else if header & 0x40 != 0 {                             // definition message
                guard pos + 5 <= end else { throw RideImportError.truncated }
                let big = b[pos + 1] == 1
                let global = Int(uint(b, pos + 2, 2, big: big))
                let count = Int(b[pos + 4])
                pos += 5
                guard pos + 3 * count <= end else { throw RideImportError.truncated }
                var fields: [(Int, Int)] = []
                for i in 0..<count { fields.append((Int(b[pos + 3 * i]), Int(b[pos + 3 * i + 1]))) }
                pos += 3 * count
                var developer = 0
                if header & 0x20 != 0 {
                    guard pos < end else { throw RideImportError.truncated }
                    let n = Int(b[pos])
                    pos += 1
                    guard pos + 3 * n <= end else { throw RideImportError.truncated }
                    for i in 0..<n { developer += Int(b[pos + 3 * i + 1]) }
                    pos += 3 * n
                }
                definitions[Int(header & 0x0F)] = Definition(bigEndian: big, global: global,
                                                             fields: fields.map { (number: $0.0, size: $0.1) },
                                                             developerSize: developer)
            } else {                                                   // data message
                guard let def = definitions[Int(header & 0x0F)], pos + def.size <= end else { throw RideImportError.truncated }
                readData(def, at: pos, compressedTimestamp: nil)
                pos += def.size
            }
        }
        guard !points.isEmpty else { throw RideImportError.noRecords }
        let sport: Sport?
        switch sportCode {
        case 1, 11, 17: sport = .running          // running, walking, hiking
        case 2: sport = .cycling
        default: sport = nil
        }
        return ActivityData(points: points, sport: sport)
    }

    private static func uint(_ b: [UInt8], _ at: Int, _ size: Int, big: Bool) -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<size {
            let byte = UInt64(b[at + (big ? i : size - 1 - i)])
            v = (v << 8) | byte
        }
        return v
    }
}

// MARK: - TCX

/// Reads time and power (`Watts`) of the trackpoints of a TCX file (Strava and Garmin export).
public enum TcxDecoder {
    public static func decode(_ data: Data) throws -> ActivityData {
        let collector = Collector()
        let parser = XMLParser(data: data)
        parser.delegate = collector
        guard parser.parse() || !collector.points.isEmpty else { throw RideImportError.notRecognised }
        guard !collector.points.isEmpty else { throw RideImportError.noRecords }
        return ActivityData(points: collector.points, sport: collector.sport)
    }

    private final class Collector: NSObject, XMLParserDelegate {
        var points: [ActivityData.Point] = []
        var sport: Sport?
        private var inPoint = false
        private var time: TimeInterval?
        private var power: Int?
        private var speed: Double?, altitude: Double?, distance: Double?
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes: [String: String] = [:]) {
            let n = local(name)
            if n == "Activity", sport == nil {
                switch attributes["Sport"]?.lowercased() {
                case "running": sport = .running
                case "biking": sport = .cycling
                default: break
                }
            }
            if n == "Trackpoint" { inPoint = true; time = nil; power = nil; speed = nil; altitude = nil; distance = nil }
            text = ""
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
            guard inPoint else { return }
            let n = local(name)
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if n == "Time" { time = Self.parseDate(value) }
            else if n == "Watts" { power = Int(value) }
            else if n == "Speed" { speed = Double(value) }                    // m/s, in the TPX extension
            else if n == "AltitudeMeters" { altitude = Double(value) }
            else if n == "DistanceMeters" { distance = Double(value) }
            else if n == "Trackpoint" {
                if let t = time { points.append(.init(time: t, power: power, speed: speed, altitude: altitude, distance: distance)) }
                inPoint = false
            }
        }

        private func local(_ name: String) -> String { name.split(separator: ":").last.map(String.init) ?? name }

        private static func parseDate(_ s: String) -> TimeInterval? {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = f.date(from: s) { return d.timeIntervalSince1970 }
            f.formatOptions = [.withInternetDateTime]
            return f.date(from: s)?.timeIntervalSince1970
        }
    }
}

// MARK: - Ride -> workout

/// Turns the power of a recorded ride into workout segments (in % of FTP) that a rider can repeat.
public enum RideToWorkout {
    public enum Detail: String, CaseIterable, Identifiable, Sendable {
        case fine, normal, coarse
        public var id: String { rawValue }
        public var title: String {
            switch self { case .fine: "Detailed"; case .normal: "Normal"; case .coarse: "Simple" }
        }
        /// Power may differ this much (in % of FTP) from a segment's average before a new segment starts.
        var tolerancePercent: Double { switch self { case .fine: 5; case .normal: 8; case .coarse: 12 } }
        /// Shorter segments are merged into their neighbour.
        var minSeconds: Double { switch self { case .fine: 10; case .normal: 20; case .coarse: 45 } }
    }

    public static let blockSeconds = 5
    public static let maxSegments = 300
    public static let minimumRideSeconds = 60

    /// - Parameter power: one value (watts) per second of riding.
    /// - Returns: segments with the average power of each stretch as % of `ftp`, within the editor's limits.
    public static func segments(power: [Double], ftp: Int, detail: Detail = .normal) throws -> [Segment] {
        guard ftp > 0 else { return [] }
        var series = power
        while let first = series.first, first < 5 { series.removeFirst() }        // not started yet
        while let last = series.last, last < 5 { series.removeLast() }            // already stopped
        guard series.count >= minimumRideSeconds else { throw RideImportError.tooShort }

        // 1. average blocks of 5 s
        var blocks: [(seconds: Double, avg: Double)] = []
        var i = 0
        while i < series.count {
            let slice = series[i..<min(i + blockSeconds, series.count)]
            blocks.append((Double(slice.count), slice.reduce(0, +) / Double(slice.count)))
            i += blockSeconds
        }

        // 2. grow segments while the power stays close; widen the tolerance until the count is reasonable
        var tolerance = detail.tolerancePercent
        var merged: [(seconds: Double, avg: Double)] = []
        repeat {
            merged = mergeBlocks(blocks, toleranceWatts: Double(ftp) * tolerance / 100, minSeconds: detail.minSeconds)
            tolerance += 2
        } while merged.count > maxSegments

        // 3. whole seconds and % FTP inside the editor's limits
        let range = WorkoutValidation.intensityRange
        var result: [Segment] = []
        var carried = 0.0
        for m in merged {
            let exact = m.seconds + carried
            let secs = max(exact.rounded(), WorkoutValidation.minSegmentSeconds)
            carried = exact - secs
            let pct = ((m.avg / Double(ftp) * 100).rounded()).clamped(to: range)
            result.append(Segment(duration: secs, startIntensity: pct))
        }
        return result
    }

    private static func mergeBlocks(_ blocks: [(seconds: Double, avg: Double)], toleranceWatts: Double,
                                    minSeconds: Double) -> [(seconds: Double, avg: Double)] {
        var out: [(seconds: Double, avg: Double)] = []
        for b in blocks {
            if var last = out.last, abs(b.avg - last.avg) <= toleranceWatts {
                let total = last.seconds + b.seconds
                last.avg = (last.avg * last.seconds + b.avg * b.seconds) / total
                last.seconds = total
                out[out.count - 1] = last
            } else {
                out.append(b)
            }
        }
        // short stretches join the neighbour that is closer in power
        while out.count > 1, let k = out.firstIndex(where: { $0.seconds < minSeconds }) {
            let target: Int
            if k == 0 { target = 1 }
            else if k == out.count - 1 { target = k - 1 }
            else { target = abs(out[k - 1].avg - out[k].avg) <= abs(out[k + 1].avg - out[k].avg) ? k - 1 : k + 1 }
            let a = out[k], c = out[target]
            let total = a.seconds + c.seconds
            out[target] = (total, (a.avg * a.seconds + c.avg * c.seconds) / total)
            out.remove(at: k)
        }
        return out
    }
}


// MARK: - Run -> workout

extension ActivityData {
    /// One entry per second of moving time: belt speed (km/h) and the incline (%) that reproduces the climbing.
    /// Like `powerPerSecond`, short gaps repeat the last record and longer ones (auto-pause) are dropped.
    /// The incline comes from the vertical change over the distance run, measured over a window of about 30 s
    /// (altitude is noisy); `nil` incline when the file has no altitude.
    public func runPerSecond(maxGap: TimeInterval = 5, window: Int = 15) -> [(speedKmh: Double, inclinePercent: Double?)] {
        let pts = points.sorted { $0.time < $1.time }
        var speeds: [Double] = []               // m/s per second
        var altitudes: [Double?] = []
        for (i, p) in pts.enumerated() {
            let gap = i + 1 < pts.count ? pts[i + 1].time - p.time : 1
            var v = p.speed
            if v == nil, i + 1 < pts.count, gap > 0, gap <= maxGap, let d0 = p.distance, let d1 = pts[i + 1].distance {
                v = max(d1 - d0, 0) / gap
            }
            let seconds = gap <= maxGap ? Int(gap.rounded()) : 1
            if seconds > 0 {
                speeds.append(contentsOf: repeatElement(max(v ?? 0, 0), count: seconds))
                altitudes.append(contentsOf: repeatElement(p.altitude, count: seconds))
            }
        }
        // distance run so far, from the speeds, and the last known altitude carried over gaps
        var distance: [Double] = [0]
        for v in speeds { distance.append(distance[distance.count - 1] + v) }
        var carried: Double?
        let alt: [Double?] = altitudes.map { a in if let a { carried = a }; return carried }

        var out: [(speedKmh: Double, inclinePercent: Double?)] = []
        for t in speeds.indices {
            var grade: Double?
            let lo = max(t - window, 0), hi = min(t + window, speeds.count - 1)
            if let a0 = alt[lo], let a1 = alt[hi] {
                let run = distance[hi + 1] - distance[lo]          // metres run between the two samples
                grade = run >= 5 ? (a1 - a0) / run * 100 : 0
            }
            out.append((speeds[t] * 3.6, grade))
        }
        return out
    }
}

extension RideToWorkout {
    /// Turns a run into segments in % of the runner's threshold speed with the incline that reproduces its
    /// climbs and descents (rounded to 0.5 %, the step treadmills use, and limited to `inclineRange`: the rider's treadmill limits).
    public static func runSegments(perSecond data: [(speedKmh: Double, inclinePercent: Double?)],
                                   thresholdSpeedKmh: Double, detail: Detail = .normal,
                                   inclineRange: ClosedRange<Double> = WorkoutValidation.inclineRange) throws -> [Segment] {
        guard thresholdSpeedKmh > 0 else { return [] }
        var series = data
        while let first = series.first, first.speedKmh < 1 { series.removeFirst() }       // not started yet
        while let last = series.last, last.speedKmh < 1 { series.removeLast() }           // already stopped
        guard series.count >= minimumRideSeconds else { throw RideImportError.tooShort }

        typealias Block = (seconds: Double, pct: Double, incline: Double)
        var blocks: [Block] = []
        var i = 0
        while i < series.count {
            let slice = series[i..<min(i + blockSeconds, series.count)]
            let n = Double(slice.count)
            let pct = slice.reduce(0) { $0 + $1.speedKmh } / n / thresholdSpeedKmh * 100
            let incline = slice.reduce(0) { $0 + ($1.inclinePercent ?? 0) } / n
            blocks.append((n, pct, incline))
            i += blockSeconds
        }

        var speedTolerance = detail.runSpeedTolerancePercent
        var inclineTolerance = detail.runInclineTolerance
        var merged: [Block] = []
        repeat {
            merged = mergeRunBlocks(blocks, speedTolerance: speedTolerance, inclineTolerance: inclineTolerance,
                                    minSeconds: detail.minSeconds)
            speedTolerance += 2
            inclineTolerance += 0.25
        } while merged.count > maxSegments

        let range = WorkoutValidation.intensityRange
        var result: [Segment] = []
        var carried = 0.0
        for m in merged {
            let exact = m.seconds + carried
            let secs = max(exact.rounded(), WorkoutValidation.minSegmentSeconds)
            carried = exact - secs
            let pct = m.pct.rounded().clamped(to: range)
            let stepped = (m.incline * 2).rounded() / 2
            let incline = stepped.clamped(to: inclineRange)
            result.append(Segment(duration: secs, startIntensity: pct, inclinePercent: incline == 0 ? nil : incline))
        }
        return result
    }

    private static func mergeRunBlocks(_ blocks: [(seconds: Double, pct: Double, incline: Double)],
                                       speedTolerance: Double, inclineTolerance: Double, minSeconds: Double)
        -> [(seconds: Double, pct: Double, incline: Double)] {
        typealias Block = (seconds: Double, pct: Double, incline: Double)
        func join(_ a: Block, _ b: Block) -> Block {
            let total = a.seconds + b.seconds
            return (total, (a.pct * a.seconds + b.pct * b.seconds) / total,
                    (a.incline * a.seconds + b.incline * b.seconds) / total)
        }
        func distance(_ a: Block, _ b: Block) -> Double {
            abs(a.pct - b.pct) / speedTolerance + abs(a.incline - b.incline) / inclineTolerance
        }
        var out: [Block] = []
        for b in blocks {
            if let last = out.last, abs(b.pct - last.pct) <= speedTolerance, abs(b.incline - last.incline) <= inclineTolerance {
                out[out.count - 1] = join(last, b)
            } else {
                out.append(b)
            }
        }
        while out.count > 1, let k = out.firstIndex(where: { $0.seconds < minSeconds }) {
            let target: Int
            if k == 0 { target = 1 }
            else if k == out.count - 1 { target = k - 1 }
            else { target = distance(out[k - 1], out[k]) <= distance(out[k + 1], out[k]) ? k - 1 : k + 1 }
            out[target] = join(out[k], out[target])
            out.remove(at: k)
        }
        return out
    }
}

extension RideToWorkout.Detail {
    /// Speed may differ this much (in % of threshold speed) from a segment's average before a new segment starts.
    var runSpeedTolerancePercent: Double { switch self { case .fine: 4; case .normal: 7; case .coarse: 11 } }
    /// Incline may differ this much (in percentage points).
    var runInclineTolerance: Double { switch self { case .fine: 0.5; case .normal: 1; case .coarse: 1.5 } }
}
