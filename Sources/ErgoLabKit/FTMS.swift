// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

// MARK: - Byte reader (little-endian, bounds-checked)

struct ByteReader {
    private let bytes: [UInt8]
    private(set) var offset = 0

    init(_ data: Data) { bytes = [UInt8](data) }

    mutating func u8() -> Int? {
        guard offset + 1 <= bytes.count else { return nil }
        defer { offset += 1 }
        return Int(bytes[offset])
    }

    mutating func u16() -> Int? {
        guard offset + 2 <= bytes.count else { return nil }
        defer { offset += 2 }
        return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
    }

    mutating func s16() -> Int? {
        guard let v = u16() else { return nil }
        return Int(Int16(truncatingIfNeeded: v))
    }

    mutating func u24() -> Int? {
        guard offset + 3 <= bytes.count else { return nil }
        defer { offset += 3 }
        return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 | Int(bytes[offset + 2]) << 16
    }

    mutating func u32() -> Int? {
        guard offset + 4 <= bytes.count else { return nil }
        defer { offset += 4 }
        return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
            | Int(bytes[offset + 2]) << 16 | Int(bytes[offset + 3]) << 24
    }
}

// MARK: - Live sample

/// One notification worth of live data. Every field is optional because
/// FTMS only sends the fields flagged as present.
public struct BikeSample: Sendable, Equatable {
    public var speedKmh: Double?
    public var cadenceRpm: Double?
    public var distanceMeters: Int?
    public var resistanceLevel: Int?
    public var powerWatts: Int?
    public var heartRate: Int?
    public var totalEnergyKcal: Int?
    public var elapsedSeconds: Int?
    /// Treadmills: current incline in percent (negative = decline).
    public var inclinePercent: Double?

    public init() {}
}

// MARK: - FTMS & friends

public enum BLE {
    // Service / characteristic short UUIDs (16-bit)
    public static let ftmsService = "1826"
    public static let indoorBikeData = "2AD2"
    public static let controlPoint = "2AD9"
    public static let machineFeature = "2ACC"
    public static let resistanceRange = "2AD6"
    public static let powerRange = "2AD8"
    public static let machineStatus = "2ADA"
    /// Treadmill Data (notify), Supported Speed Range and Supported Inclination Range (read).
    public static let treadmillData = "2ACD"
    public static let speedRange = "2AD4"
    public static let inclinationRange = "2AD5"

    public static let heartRateService = "180D"
    public static let heartRateMeasurement = "2A37"
    public static let cyclingPowerService = "1818"
    public static let cyclingPowerMeasurement = "2A63"
    public static let cscService = "1816"
    public static let cscMeasurement = "2A5B"

    /// Device Information service (0x180A) characteristics and their labels, in display order.
    public static let deviceInfoNames: [(uuid: String, label: String)] = [
        ("2A29", "Manufacturer"), ("2A24", "Model"), ("2A25", "Serial number"),
        ("2A27", "Hardware"), ("2A26", "Firmware"), ("2A28", "Software"),
    ]

    public static func deviceInfoLabel(for uuid: String) -> String? {
        deviceInfoNames.first { $0.uuid.caseInsensitiveCompare(uuid) == .orderedSame }?.label
    }
}

public enum FTMS {

    /// Parses an Indoor Bike Data (0x2AD2) notification.
    ///
    /// Flags (uint16, little-endian); a field is present when its bit is set,
    /// except bit 0 ("More Data") which is inverted: **speed is present when bit 0 is 0**.
    ///
    /// | bit | field                   | size | unit        |
    /// |-----|-------------------------|------|-------------|
    /// | 0   | instantaneous speed *   | u16  | 0.01 km/h   |
    /// | 1   | average speed           | u16  | 0.01 km/h   |
    /// | 2   | instantaneous cadence   | u16  | 0.5 rpm     |
    /// | 3   | average cadence         | u16  | 0.5 rpm     |
    /// | 4   | total distance          | u24  | m           |
    /// | 5   | resistance level        | s16  | unitless    |
    /// | 6   | instantaneous power     | s16  | W           |
    /// | 7   | average power           | s16  | W           |
    /// | 8   | expended energy         | u16 total, u16 /h, u8 /min | kcal |
    /// | 9   | heart rate              | u8   | bpm         |
    /// | 10  | metabolic equivalent    | u8   | 0.1 MET     |
    /// | 11  | elapsed time            | u16  | s           |
    /// | 12  | remaining time          | u16  | s           |
    public static func parseIndoorBikeData(_ data: Data) -> BikeSample? {
        var r = ByteReader(data)
        guard let flags = r.u16() else { return nil }
        var s = BikeSample()

        if flags & 0x0001 == 0 {
            guard let v = r.u16() else { return nil }
            s.speedKmh = Double(v) / 100
        }
        if flags & 0x0002 != 0 { guard r.u16() != nil else { return nil } }
        if flags & 0x0004 != 0 {
            guard let v = r.u16() else { return nil }
            s.cadenceRpm = Double(v) / 2
        }
        if flags & 0x0008 != 0 { guard r.u16() != nil else { return nil } }
        if flags & 0x0010 != 0 {
            guard let v = r.u24() else { return nil }
            s.distanceMeters = v
        }
        if flags & 0x0020 != 0 {
            guard let v = r.s16() else { return nil }
            s.resistanceLevel = v
        }
        if flags & 0x0040 != 0 {
            guard let v = r.s16() else { return nil }
            s.powerWatts = v
        }
        if flags & 0x0080 != 0 { guard r.s16() != nil else { return nil } }
        if flags & 0x0100 != 0 {
            guard let total = r.u16(), r.u16() != nil, r.u8() != nil else { return nil }
            if total != 0xFFFF { s.totalEnergyKcal = total }   // 0xFFFF = not available
        }
        if flags & 0x0200 != 0 {
            guard let v = r.u8() else { return nil }
            s.heartRate = v
        }
        if flags & 0x0400 != 0 { guard r.u8() != nil else { return nil } }
        if flags & 0x0800 != 0 {
            guard let v = r.u16() else { return nil }
            s.elapsedSeconds = v
        }
        return s
    }

    /// Parses a Treadmill Data (0x2ACD) notification.
    ///
    /// Flags (uint16, little-endian); as for the bike, **instantaneous speed is present when bit 0 is 0**.
    ///
    /// | bit | field                  | size                 | unit     |
    /// |-----|------------------------|----------------------|----------|
    /// | 0   | instantaneous speed *  | u16                  | 0.01 km/h |
    /// | 1   | average speed          | u16                  | 0.01 km/h |
    /// | 2   | total distance         | u24                  | m        |
    /// | 3   | inclination, ramp angle| s16, s16             | 0.1 %, 0.1 ° (0x7FFF = n/a) |
    /// | 4   | elevation gain         | u16 positive, u16 negative | 0.1 m |
    /// | 5   | instantaneous pace     | u8                   | 0.1 km/min |
    /// | 6   | average pace           | u8                   | 0.1 km/min |
    /// | 7   | expended energy        | u16 total, u16 /h, u8 /min | kcal |
    /// | 8   | heart rate             | u8                   | bpm      |
    /// | 9   | metabolic equivalent   | u8                   | 0.1 MET  |
    /// | 10  | elapsed time           | u16                  | s        |
    /// | 11  | remaining time         | u16                  | s        |
    /// | 12  | force on belt, power   | s16, s16             | N, W     |
    ///
    /// Heart rate 0 and 0xFFFF / 0xFF "not available" values are dropped.
    public static func parseTreadmillData(_ data: Data) -> BikeSample? {
        var r = ByteReader(data)
        guard let flags = r.u16() else { return nil }
        var s = BikeSample()

        if flags & 0x0001 == 0 {
            guard let v = r.u16() else { return nil }
            s.speedKmh = Double(v) / 100
        }
        if flags & 0x0002 != 0 { guard r.u16() != nil else { return nil } }
        if flags & 0x0004 != 0 {
            guard let v = r.u24() else { return nil }
            s.distanceMeters = v
        }
        if flags & 0x0008 != 0 {
            guard let incline = r.s16(), r.s16() != nil else { return nil }
            if incline != 0x7FFF { s.inclinePercent = Double(incline) / 10 }
        }
        if flags & 0x0010 != 0 { guard r.u16() != nil, r.u16() != nil else { return nil } }
        if flags & 0x0020 != 0 { guard r.u8() != nil else { return nil } }
        if flags & 0x0040 != 0 { guard r.u8() != nil else { return nil } }
        if flags & 0x0080 != 0 {
            guard let total = r.u16(), r.u16() != nil, r.u8() != nil else { return nil }
            if total != 0xFFFF { s.totalEnergyKcal = total }
        }
        if flags & 0x0100 != 0 {
            guard let v = r.u8() else { return nil }
            if v > 0, v != 0xFF { s.heartRate = v }
        }
        if flags & 0x0200 != 0 { guard r.u8() != nil else { return nil } }
        if flags & 0x0400 != 0 {
            guard let v = r.u16() else { return nil }
            s.elapsedSeconds = v
        }
        if flags & 0x0800 != 0 { guard r.u16() != nil else { return nil } }
        if flags & 0x1000 != 0 {
            guard r.s16() != nil, let p = r.s16() else { return nil }
            if p != 0x7FFF { s.powerWatts = p }
        }
        return s
    }

    // MARK: Control point

    public enum ControlPoint: Equatable, Sendable {
        case requestControl
        case reset
        /// Resistance level; the protocol resolution is 0.1.
        case setTargetResistance(Double)
        /// Raw protocol units (0.1 resolution, one byte, so 0...255). Use this together with the
        /// bike's reported range (0x2AD6) rather than guessing the scale.
        case setTargetResistanceRaw(Int)
        /// Two-byte little-endian variant for bikes whose range (0x2AD6) exceeds 25.5. Not in the FTMS
        /// spec: only use it when the bike's response confirms it (the R-Q002 range goes up to 800 raw).
        case setTargetResistanceWide(Int)
        /// ERG mode: the bike holds this power regardless of cadence.
        case setTargetPower(Int)
        /// A complete, pre-encoded payload (used for the resistance encodings the bike may expect).
        case rawPayload(Data)
        case start
        case stop
        case pause
        /// Treadmill belt speed in km/h (protocol resolution 0.01).
        case setTargetSpeed(Double)
        /// Treadmill incline in percent (protocol resolution 0.1, signed).
        case setTargetInclination(Double)
        /// Simulation mode with a fixed rolling-resistance/drag model.
        case setSimulation(gradePercent: Double)

        public var encoded: Data {
            var d = Data()
            switch self {
            case .requestControl: d.append(0x00)
            case .reset: d.append(0x01)
            case .setTargetResistance(let level):
                d.append(0x04)
                d.append(UInt8(clamping: Int((level * 10).rounded())))
            case .setTargetResistanceRaw(let raw):
                d.append(0x04)
                d.append(UInt8(clamping: raw))
            case .setTargetResistanceWide(let raw):
                d.append(0x04)
                d.appendLE16(UInt16(clamping: max(0, raw)))
            case .rawPayload(let data): d.append(data)
            case .setTargetPower(let watts):
                d.append(0x05)
                d.appendLE16(UInt16(bitPattern: Int16(clamping: max(0, watts))))
            case .setTargetSpeed(let kmh):
                d.append(0x02)
                d.appendLE16(UInt16(clamping: Int((max(kmh, 0) * 100).rounded())))
            case .setTargetInclination(let pct):
                d.append(0x03)
                d.appendLE16(UInt16(bitPattern: Int16(clamping: Int((pct * 10).rounded()))))
            case .start: d.append(0x07)
            case .stop: d.append(contentsOf: [0x08, 0x01])
            case .pause: d.append(contentsOf: [0x08, 0x02])
            case .setSimulation(let grade):
                d.append(0x11)
                d.appendLE16(0)                                            // wind speed 0.001 m/s
                d.appendLE16(UInt16(bitPattern: Int16(clamping: Int((grade * 100).rounded()))))
                d.append(40)                                               // Crr 0.0040
                d.append(51)                                               // Cw 0.51 kg/m
            }
            return d
        }
    }

    public struct ControlResponse: Equatable, Sendable {
        public enum Result: Int, Sendable {
            case success = 1, notSupported, invalidParameter, operationFailed, controlNotPermitted
        }
        public var requestOpCode: UInt8
        public var result: Result
    }

    /// Control-point indication: `[0x80, requestOpCode, resultCode, ...]`.
    public static func parseControlResponse(_ data: Data) -> ControlResponse? {
        var r = ByteReader(data)
        guard r.u8() == 0x80, let op = r.u8(), let code = r.u8(),
              let result = ControlResponse.Result(rawValue: code) else { return nil }
        return ControlResponse(requestOpCode: UInt8(op), result: result)
    }
}

// MARK: - Ranges (0x2AD6 resistance, 0x2AD8 power)

extension FTMS {
    /// Raw protocol values: resistance levels are in 0.1 units, power is in watts.
    public struct ValueRange: Equatable, Sendable {
        public var min: Int
        public var max: Int
        public var step: Int
    }

    /// Supported Resistance Level Range / Supported Power Range: min s16, max s16, step u16.
    public static func parseRange(_ data: Data) -> ValueRange? {
        var r = ByteReader(data)
        guard let lo = r.s16(), let hi = r.s16(), let step = r.u16(), lo <= hi else { return nil }
        return ValueRange(min: lo, max: hi, step: step)
    }
}

// MARK: - Fitness Machine Feature (0x2ACC)

extension FTMS {
    /// What the machine can measure and what it lets you control. Read this once after connecting;
    /// don't assume ERG (target power) is available.
    public struct MachineFeatures: Equatable, Sendable {
        // Fitness Machine Features (first uint32)
        public var cadence = false
        public var totalDistance = false
        public var resistanceLevel = false
        public var expendedEnergy = false
        public var heartRate = false
        public var elapsedTime = false
        public var powerMeasurement = false
        public var inclination = false
        // Target Setting Features (second uint32)
        public var targetResistance = false
        public var targetPower = false
        public var simulation = false
        /// Treadmills: the belt speed and the incline can be set.
        public var targetSpeed = false
        public var targetInclination = false
    }

    public static func parseFeatures(_ data: Data) -> MachineFeatures? {
        var r = ByteReader(data)
        guard let f = r.u32(), let t = r.u32() else { return nil }
        func bit(_ v: Int, _ n: Int) -> Bool { v & (1 << n) != 0 }
        var m = MachineFeatures()
        m.cadence = bit(f, 1)
        m.totalDistance = bit(f, 2)
        m.resistanceLevel = bit(f, 7)
        m.expendedEnergy = bit(f, 9)
        m.heartRate = bit(f, 10)
        m.elapsedTime = bit(f, 12)
        m.powerMeasurement = bit(f, 14)
        m.inclination = bit(f, 3)
        m.targetSpeed = bit(t, 0)
        m.targetInclination = bit(t, 1)
        m.targetResistance = bit(t, 2)
        m.targetPower = bit(t, 3)
        m.simulation = bit(t, 13)
        return m
    }
}

// MARK: - Heart rate, power meter, cadence sensor

public enum Sensors {
    /// Heart Rate Measurement (0x2A37): bit 0 of flags = value is u16 instead of u8.
    public static func parseHeartRate(_ data: Data) -> Int? {
        var r = ByteReader(data)
        guard let flags = r.u8() else { return nil }
        return flags & 0x01 == 0 ? r.u8() : r.u16()
    }

    /// Cycling Power Measurement (0x2A63): flags u16, then instantaneous power s16.
    public static func parseCyclingPower(_ data: Data) -> Int? {
        var r = ByteReader(data)
        guard r.u16() != nil else { return nil }
        return r.s16()
    }
}

/// Cadence from a CSC sensor (0x2A5B) needs two consecutive crank events:
/// rpm = Δrevs / (Δtime/1024) × 60, with both counters wrapping at 16 bit.
public struct CadenceCalculator: Sendable {
    private var lastRevs: Int?
    private var lastTime: Int?

    public init() {}

    /// Returns `nil` when there is no *new* crank event; the caller should treat
    /// ~2–3 s of nils as 0 rpm.
    public mutating func update(_ data: Data) -> Double? {
        var r = ByteReader(data)
        guard let flags = r.u8() else { return nil }
        if flags & 0x01 != 0 {                       // wheel data present: skip it
            guard r.u32() != nil, r.u16() != nil else { return nil }
        }
        guard flags & 0x02 != 0, let revs = r.u16(), let time = r.u16() else { return nil }
        defer { lastRevs = revs; lastTime = time }
        guard let pr = lastRevs, let pt = lastTime else { return nil }
        let dRevs = (revs - pr + 65536) % 65536
        let dTime = (time - pt + 65536) % 65536
        guard dTime > 0 else { return nil }
        return Double(dRevs) / (Double(dTime) / 1024.0) * 60.0
    }
}

// MARK: - Data helpers

extension Data {
    mutating func appendLE16(_ v: UInt16) {
        append(UInt8(v & 0xFF))
        append(UInt8(v >> 8))
    }
}
