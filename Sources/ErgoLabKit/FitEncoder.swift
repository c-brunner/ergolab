// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

// MARK: - Recording

public struct RideSample: Codable, Hashable, Sendable {
    public var power: Int?
    public var cadence: Int?
    public var speedKmh: Double?
    /// Cumulative, from the bike. If nil the encoder integrates speed.
    public var distanceMeters: Double?
    public var heartRate: Int?
    /// Treadmill incline in percent; `nil` for bikes and for samples recorded before treadmills existed.
    public var inclinePercent: Double?
    /// The workout's own target at this second (not a value the rider picked by hand): watts for bikes, belt speed for
    /// treadmills. `nil` in free segments and for rides recorded before the execution score existed.
    public var targetPower: Int?
    public var targetSpeedKmh: Double?

    /// Height gained (negative: lost) during this one-second sample, in metres: the treadmill does not report
    /// elevation, so it is speed x incline (belt speed taken as the horizontal speed; the difference is below 0.5 %).
    public var elevationDelta: Double {
        guard let v = speedKmh, let grade = inclinePercent else { return 0 }
        return v / 3.6 * grade / 100
    }

    public init(power: Int? = nil, cadence: Int? = nil, speedKmh: Double? = nil,
                distanceMeters: Double? = nil, heartRate: Int? = nil, inclinePercent: Double? = nil,
                targetPower: Int? = nil, targetSpeedKmh: Double? = nil) {
        self.power = power; self.cadence = cadence; self.speedKmh = speedKmh
        self.distanceMeters = distanceMeters; self.heartRate = heartRate
        self.inclinePercent = inclinePercent
        self.targetPower = targetPower; self.targetSpeedKmh = targetSpeedKmh
    }
}

public struct RideRecording: Sendable {
    public var start: Date
    /// One sample per second.
    public var samples: [RideSample]
    public var calories: Int
    public var sport: Sport

    public init(start: Date, samples: [RideSample], calories: Int, sport: Sport = .cycling) {
        self.start = start; self.samples = samples; self.calories = calories; self.sport = sport
    }
}

// MARK: - FIT encoder

/// Minimal FIT "activity" file: file_id, event(start), records @1 Hz, event(stop), lap, session, activity.
/// Accepted by Garmin Connect and Strava as a manual upload.
public enum FitEncoder {
    /// FIT timestamps count seconds since 1989-12-31 00:00:00 UTC.
    static let fitEpochOffset: TimeInterval = 631_065_600

    static func fitTime(_ d: Date) -> UInt64 {
        UInt64(max(0, d.timeIntervalSince1970 - fitEpochOffset))
    }

    // Base types
    private static let tEnum: UInt8 = 0x00
    private static let tU8: UInt8 = 0x02
    private static let tS16: UInt8 = 0x83
    private static let tU16: UInt8 = 0x84
    private static let tU32: UInt8 = 0x86

    // "Invalid" markers
    private static let inv8: UInt64 = 0xFF
    private static let inv16: UInt64 = 0xFFFF
    private static let inv32: UInt64 = 0xFFFF_FFFF

    struct Field {
        let num: UInt8, size: Int, base: UInt8
        init(_ num: UInt8, _ size: Int, _ base: UInt8) { self.num = num; self.size = size; self.base = base }
    }

    struct Writer {
        var body: [UInt8] = []

        mutating func define(local: UInt8, global: UInt16, fields: [Field]) {
            body.append(0x40 | local)                 // definition message header
            body.append(0)                            // reserved
            body.append(0)                            // architecture: little endian
            body.append(contentsOf: FitEncoder.le(UInt64(global), 2))
            body.append(UInt8(fields.count))
            for f in fields { body.append(contentsOf: [f.num, UInt8(f.size), f.base]) }
        }

        /// `values` must follow the field order of the definition.
        mutating func write(local: UInt8, fields: [Field], values: [UInt64]) {
            precondition(fields.count == values.count)
            body.append(local & 0x0F)
            for (f, v) in zip(fields, values) {          // little endian, straight into the buffer (no array per field)
                var rest = v
                for _ in 0..<f.size { body.append(UInt8(truncatingIfNeeded: rest)); rest >>= 8 }
            }
        }
    }

    static func le(_ v: UInt64, _ size: Int) -> [UInt8] {
        (0..<size).map { UInt8((v >> (8 * UInt64($0))) & 0xFF) }
    }

    private static let crcTable: [UInt16] = [0x0000, 0xCC01, 0xD801, 0x1400, 0xF001, 0x3C00, 0x2800, 0xE401,
                                             0xA001, 0x6C00, 0x7800, 0xB401, 0x5000, 0x9C01, 0x8801, 0x4400]

    /// FIT CRC-16 (nibble table version from the FIT SDK).
    static func crc16(_ bytes: [UInt8], seed: UInt16 = 0) -> UInt16 {
        let table = crcTable
        var crc = seed
        for byte in bytes {
            var tmp = table[Int(crc & 0xF)]
            crc = (crc >> 4) & 0x0FFF
            crc = crc ^ tmp ^ table[Int(byte & 0xF)]
            tmp = table[Int(crc & 0xF)]
            crc = (crc >> 4) & 0x0FFF
            crc = crc ^ tmp ^ table[Int((byte >> 4) & 0xF)]
        }
        return crc
    }

    public static func encode(_ ride: RideRecording) -> Data {
        var w = Writer()
        w.body.reserveCapacity(ride.samples.count * 24 + 1024)
        let n = ride.samples.count
        let start = fitTime(ride.start)
        let end = start + UInt64(n)
        let elapsedMs = UInt64(n) * 1000

        // ---- aggregates ----
        let powers = ride.samples.compactMap(\.power)
        let cads = ride.samples.compactMap(\.cadence)
        let hrs = ride.samples.compactMap(\.heartRate)
        let speeds = ride.samples.compactMap(\.speedKmh)
        /// Speed in km/h as the FIT uint16 (0.001 m/s).
        func speedValue(_ kmh: Double) -> UInt64 { UInt64(max(0, min(kmh / 3.6 * 1000, 65534))) }
        func avg(_ a: [Int]) -> UInt64 { a.isEmpty ? 0 : UInt64((Double(a.reduce(0, +)) / Double(a.count)).rounded()) }

        /// Grade in percent as the FIT sint16 (0.01 %); 0x7FFF = not available.
        func grade(_ percent: Double?) -> UInt64 {
            percent.map { UInt64(UInt16(bitPattern: Int16(clamping: Int(($0 * 100).rounded())))) } ?? 0x7FFF
        }
        /// Altitude in metres above the start as the FIT uint16 (scale 5, offset 500 m).
        func altitudeValue(_ metres: Double) -> UInt64 { UInt64(max(0, min((metres + 500) * 5, 65534))) }

        // ---- 0: file_id ----
        let fileId = [Field(0, 1, tEnum), Field(1, 2, tU16), Field(2, 2, tU16), Field(4, 4, tU32)]
        w.define(local: 0, global: 0, fields: fileId)
        w.write(local: 0, fields: fileId, values: [4 /* activity */, 255 /* development */, 0, start])

        // ---- 21: event (timer start) ----
        let event = [Field(253, 4, tU32), Field(0, 1, tEnum), Field(1, 1, tEnum)]
        w.define(local: 1, global: 21, fields: event)
        w.write(local: 1, fields: event, values: [start, 0 /* timer */, 0 /* start */])

        // ---- 20: records ----
        let running = ride.sport == .running
        // Runs have no power; they carry the incline as `grade` (field 9, 0.01 %) instead.
        let rec = running
            ? [Field(253, 4, tU32), Field(4, 1, tU8), Field(6, 2, tU16), Field(5, 4, tU32), Field(3, 1, tU8), Field(9, 2, tS16),
               Field(2, 2, tU16)]
            : [Field(253, 4, tU32), Field(7, 2, tU16), Field(4, 1, tU8),
               Field(6, 2, tU16), Field(5, 4, tU32), Field(3, 1, tU8)]
        w.define(local: 2, global: 20, fields: rec)
        var distance = 0.0
        var altitude = 0.0                       // runs: metres above the start, integrated from speed x incline
        var lowestAltitude = 0.0, highestAltitude = 0.0
        for (i, s) in ride.samples.enumerated() {
            altitude += s.elevationDelta
            lowestAltitude = min(lowestAltitude, altitude)
            highestAltitude = max(highestAltitude, altitude)
            if let d = s.distanceMeters { distance = d }
            else if let v = s.speedKmh { distance += v / 3.6 }
            let speed = s.speedKmh.map { UInt64(max(0, $0 / 3.6 * 1000)) } ?? inv16     // 0.001 m/s
            if running {
                w.write(local: 2, fields: rec, values: [
                    start + UInt64(i),
                    s.cadence.map { UInt64(max(0, min($0, 254))) } ?? inv8,
                    speed,
                    UInt64(max(0, distance * 100)),
                    s.heartRate.map { UInt64(max(0, min($0, 254))) } ?? inv8,
                    grade(s.inclinePercent),
                    altitudeValue(altitude)
                ])
            } else {
                w.write(local: 2, fields: rec, values: [
                    start + UInt64(i),
                    s.power.map { UInt64(max(0, $0)) } ?? inv16,
                    s.cadence.map { UInt64(max(0, min($0, 254))) } ?? inv8,
                    speed,
                    UInt64(max(0, distance * 100)),                                         // 0.01 m
                    s.heartRate.map { UInt64(max(0, min($0, 254))) } ?? inv8
                ])
            }
        }
        let totalDistanceCm = UInt64(max(0, distance * 100))

        // ---- 21: event (timer stop) ----
        w.write(local: 1, fields: event, values: [end, 0, 4 /* stop_all */])

        // ---- 19: lap ----
        let lap = [Field(253, 4, tU32), Field(2, 4, tU32), Field(7, 4, tU32), Field(8, 4, tU32),
                   Field(9, 4, tU32), Field(21, 2, tU16), Field(22, 2, tU16), Field(0, 1, tEnum), Field(1, 1, tEnum)]
        w.define(local: 3, global: 19, fields: lap)
        w.write(local: 3, fields: lap, values: [
            end, start, elapsedMs, elapsedMs, totalDistanceCm,
            running ? UInt64(ride.elevation.ascent.rounded()) : inv16,                  // lap total ascent (m)
            running ? UInt64(ride.elevation.descent.rounded()) : inv16,                 // lap total descent (m)
            9 /* lap */, 1 /* stop */
        ])

        // ---- 18: session ----
        let session = [Field(253, 4, tU32), Field(2, 4, tU32), Field(7, 4, tU32), Field(8, 4, tU32),
                       Field(9, 4, tU32), Field(5, 1, tEnum), Field(6, 1, tEnum), Field(11, 2, tU16),
                       Field(16, 1, tU8), Field(17, 1, tU8), Field(18, 1, tU8),
                       Field(20, 2, tU16), Field(21, 2, tU16), Field(22, 2, tU16), Field(23, 2, tU16),
                       Field(25, 2, tU16), Field(26, 2, tU16),
                       Field(14, 2, tU16), Field(15, 2, tU16),                          // avg and max speed (0.001 m/s)
                       Field(52, 2, tS16), Field(53, 2, tS16), Field(54, 2, tS16),      // avg, max positive, max negative grade (0.01 %)
                       Field(70, 2, tU16), Field(71, 2, tU16),                          // max and min altitude (scale 5, offset 500 m)
                       Field(0, 1, tEnum), Field(1, 1, tEnum)]
        w.define(local: 4, global: 18, fields: session)
        w.write(local: 4, fields: session, values: [
            end, start, elapsedMs, elapsedMs, totalDistanceCm,
            running ? 1 /* running */ : 2 /* cycling */, running ? 1 /* treadmill */ : 6 /* indoor_cycling */,
            UInt64(max(0, ride.calories)),
            hrs.isEmpty ? inv8 : avg(hrs), hrs.isEmpty ? inv8 : UInt64(hrs.max()!),
            cads.isEmpty ? inv8 : avg(cads),
            powers.isEmpty ? inv16 : avg(powers), powers.isEmpty ? inv16 : UInt64(max(0, powers.max()!)),
            running ? UInt64(ride.elevation.ascent.rounded()) : inv16,                  // total ascent (m)
            running ? UInt64(ride.elevation.descent.rounded()) : inv16,                 // total descent (m)
            0, 1,                                                                        // first lap index, number of laps
            speeds.isEmpty ? inv16 : speedValue(speeds.reduce(0, +) / Double(speeds.count)),
            speeds.isEmpty ? inv16 : speedValue(speeds.max() ?? 0),
            grade(running ? ride.inclineSummary?.average : nil),
            grade(running ? ride.inclineSummary?.maxClimb : nil),
            grade(running ? ride.inclineSummary?.maxDescent : nil),
            running ? altitudeValue(highestAltitude) : inv16,
            running ? altitudeValue(lowestAltitude) : inv16,
            8 /* session */, 1 /* stop */
        ])

        // ---- 34: activity ----
        let activity = [Field(253, 4, tU32), Field(0, 4, tU32), Field(1, 2, tU16),
                        Field(2, 1, tEnum), Field(3, 1, tEnum), Field(4, 1, tEnum)]
        w.define(local: 5, global: 34, fields: activity)
        w.write(local: 5, fields: activity, values: [end, elapsedMs, 1, 0 /* manual */, 26 /* activity */, 1])

        // ---- file header + trailing CRC ----
        var header: [UInt8] = [14, 0x20]                       // header size, protocol 2.0
        header += le(2100, 2)                                  // profile version 21.00
        header += le(UInt64(w.body.count), 4)                  // data size
        header += Array(".FIT".utf8)
        header += le(UInt64(crc16(header)), 2)                 // header CRC

        var file = header + w.body
        file += le(UInt64(crc16(file)), 2)                     // file CRC
        return Data(file)
    }
}
