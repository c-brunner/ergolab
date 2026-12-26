// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

// MARK: - Hex helpers

enum Hex {
    static func string(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    static func string(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    /// `Data([0x64, 0x00])`, ready to paste into a unit test.
    static func swiftData(_ data: Data) -> String {
        "Data([" + data.map { String(format: "0x%02X", $0) }.joined(separator: ", ") + "])"
    }

    /// Accepts "05 64 00", "0x05,0x64,0x00" or "056400".
    static func parse(_ text: String) -> Data? {
        let cleaned = text
            .replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
            .filter { !$0.isWhitespace && $0 != "," }
        guard !cleaned.isEmpty, cleaned.count % 2 == 0 else { return nil }
        var out = Data()
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let byte = UInt8(cleaned[index..<next], radix: 16) else { return nil }
            out.append(byte)
            index = next
        }
        return out
    }
}

func g(_ value: Double) -> String { String(format: "%g", value) }

// MARK: - Little-endian reader

struct Reader {
    private let bytes: [UInt8]
    private(set) var offset = 0

    init(_ data: Data) { bytes = [UInt8](data) }

    var remaining: Int { bytes.count - offset }
    var rest: [UInt8] { Array(bytes[offset...]) }

    mutating func u8() -> Int? {
        guard remaining >= 1 else { return nil }
        defer { offset += 1 }
        return Int(bytes[offset])
    }

    mutating func u16() -> Int? {
        guard remaining >= 2 else { return nil }
        defer { offset += 2 }
        return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
    }

    mutating func s16() -> Int? {
        guard let v = u16() else { return nil }
        return Int(Int16(truncatingIfNeeded: v))
    }

    mutating func u24() -> Int? {
        guard remaining >= 3 else { return nil }
        defer { offset += 3 }
        return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 | Int(bytes[offset + 2]) << 16
    }

    mutating func u32() -> Int? {
        guard remaining >= 4 else { return nil }
        defer { offset += 4 }
        return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
            | Int(bytes[offset + 2]) << 16 | Int(bytes[offset + 3]) << 24
    }
}

// MARK: - Indoor Bike Data (0x2AD2)

struct BikeDataDecoded {
    var flags: UInt16 = 0
    var values: [String: Double] = [:]
    var parts: [String] = []
    var extraBytes: [UInt8] = []
    var truncatedAt: String?
    var reservedBitsSet = false

    var text: String {
        var s = String(format: "flags 0x%04X", flags)
        s += " → " + (parts.isEmpty ? "(no fields)" : parts.joined(separator: ", "))
        if reservedBitsSet { s += " | RESERVED FLAG BITS SET" }
        if let t = truncatedAt { s += " | TRUNCATED at \(t)" }
        if !extraBytes.isEmpty { s += " | EXTRA BYTES: " + Hex.string(extraBytes) }
        return s
    }
}

private enum FieldKind { case u8, u16, s16, u24, energy }

private struct BikeField {
    let bit: Int
    let invertedFlag: Bool      // bit 0 means "more data", so speed is present when it is CLEAR
    let name: String
    let key: String
    let scale: Double
    let unit: String
    let kind: FieldKind
}

private let bikeFields: [BikeField] = [
    BikeField(bit: 0, invertedFlag: true, name: "speed", key: "speed", scale: 0.01, unit: "km/h", kind: .u16),
    BikeField(bit: 1, invertedFlag: false, name: "avg speed", key: "avgSpeed", scale: 0.01, unit: "km/h", kind: .u16),
    BikeField(bit: 2, invertedFlag: false, name: "cadence", key: "cadence", scale: 0.5, unit: "rpm", kind: .u16),
    BikeField(bit: 3, invertedFlag: false, name: "avg cadence", key: "avgCadence", scale: 0.5, unit: "rpm", kind: .u16),
    BikeField(bit: 4, invertedFlag: false, name: "distance", key: "distance", scale: 1, unit: "m", kind: .u24),
    BikeField(bit: 5, invertedFlag: false, name: "resistance", key: "resistance", scale: 1, unit: "", kind: .s16),
    BikeField(bit: 6, invertedFlag: false, name: "power", key: "power", scale: 1, unit: "W", kind: .s16),
    BikeField(bit: 7, invertedFlag: false, name: "avg power", key: "avgPower", scale: 1, unit: "W", kind: .s16),
    BikeField(bit: 8, invertedFlag: false, name: "energy", key: "energy", scale: 1, unit: "kcal", kind: .energy),
    BikeField(bit: 9, invertedFlag: false, name: "heart rate", key: "heartRate", scale: 1, unit: "bpm", kind: .u8),
    BikeField(bit: 10, invertedFlag: false, name: "MET", key: "met", scale: 0.1, unit: "", kind: .u8),
    BikeField(bit: 11, invertedFlag: false, name: "elapsed", key: "elapsed", scale: 1, unit: "s", kind: .u16),
    BikeField(bit: 12, invertedFlag: false, name: "remaining", key: "remaining", scale: 1, unit: "s", kind: .u16)
]

// MARK: - Decoders

enum Decode {

    static let serviceNames: [String: String] = [
        "1826": "Fitness Machine (FTMS)",
        "1818": "Cycling Power",
        "1816": "Cycling Speed and Cadence",
        "180A": "Device Information",
        "180D": "Heart Rate",
        "1800": "Generic Access",
        "1801": "Generic Attribute",
        "FE59": "Nordic DFU (firmware update): hands off",
        "6E40FEC1-B5A3-F393-E0A9-E50E24DCCA9E": "Tacx FE-C over BLE",
        "00000001-21A4-11E8-8812-000C2920EFFF": "Vendor service (unknown)"
    ]

    static let charNames: [String: String] = [
        "2ACC": "Fitness Machine Feature",
        "2AD2": "Indoor Bike Data",
        "2AD3": "Training Status",
        "2ACD": "Treadmill Data",
        "2AD4": "Supported Speed Range",
        "2AD5": "Supported Inclination Range",
        "2AD6": "Supported Resistance Level Range",
        "2AD8": "Supported Power Range",
        "2ADA": "Fitness Machine Status",
        "2AD9": "Fitness Machine Control Point",
        "2A63": "Cycling Power Measurement",
        "2A65": "Cycling Power Feature",
        "2A5B": "CSC Measurement",
        "2A5C": "CSC Feature",
        "2A5D": "Sensor Location",
        "2A55": "SC Control Point",
        "2A37": "Heart Rate Measurement",
        "2A29": "Manufacturer Name",
        "2A24": "Model Number",
        "2A25": "Serial Number",
        "2A27": "Hardware Revision",
        "2A26": "Firmware Revision",
        "2A28": "Software Revision",
        "2A23": "System ID",
        "2A05": "Service Changed",
        "6E40FEC2-B5A3-F393-E0A9-E50E24DCCA9E": "Tacx FE-C data (notify)",
        "6E40FEC3-B5A3-F393-E0A9-E50E24DCCA9E": "Tacx FE-C command (write)"
    ]

    /// A Tacx FE-C message (ANT+ frame: A4, length, type, channel, 8 byte page, XOR checksum), as the iOS app reads it.
    static func fec(_ data: Data) -> String {
        let b = [UInt8](data)
        guard b.count >= 13, b[0] == 0xA4 else { return "not an FE-C frame (\(b.count) bytes)" }
        let sumOK = b[0..<12].reduce(0, ^) == b[12]
        let p = Array(b[4..<12])
        var text: String
        switch p[0] {
        case 16:
            let speed = Int(p[4]) | Int(p[5]) << 8
            text = "page 16 general: speed " + (speed == 0xFFFF ? "n/a" : g(Double(speed) * 0.0036) + " km/h")
                + ", heart rate " + (p[6] == 0xFF || p[6] == 0 ? "n/a" : "\(p[6])") + ", elapsed " + g(Double(p[2]) * 0.25) + " s"
        case 25:
            let power = Int(p[5]) | Int(p[6] & 0x0F) << 8
            text = "page 25 trainer: cadence " + (p[2] == 0xFF ? "n/a" : "\(p[2]) rpm") + ", power " + (power == 0xFFF ? "n/a" : "\(power) W")
                + ", target power " + ["reached or none", "speed too low", "speed too high", "limit reached"][Int(p[7] & 3)]
                + ", status bits 0x" + String(p[6] >> 4, radix: 16)
        case 71:
            text = "page 71 command status: last command \(p[1]), result " + ["success", "fail", "not supported", "rejected"][min(Int(p[3]), 3)] + (p[3] == 255 ? " (uninitialised)" : "")
        case 80: text = "page 80 manufacturer"
        case 81: text = "page 81 product"
        case 48: text = "page 48 basic resistance \(p[7]) × 0.5 %"
        case 49: text = "page 49 target power " + g(Double(Int(p[6]) | Int(p[7]) << 8) / 4) + " W"
        case 51: text = "page 51 grade " + g(Double(Int(p[5]) | Int(p[6]) << 8) / 100 - 200) + " %"
        case 55: text = "page 55 rider weight " + g(Double(Int(p[1]) | Int(p[2]) << 8) / 100) + " kg"
        default: text = "page \(p[0])"
        }
        return text + (sumOK ? "" : "  [CHECKSUM WRONG]")
    }

    static func shortUUID(ofKey key: String) -> String {
        key.split(separator: "/").last.map(String.init) ?? key
    }

    static func title(forKey key: String) -> String {
        let short = shortUUID(ofKey: key)
        if let name = charNames[short] { return name }
        if short.count > 8 { return "Vendor " + short.prefix(8) }
        return short
    }

    static func describe(key: String, data: Data) -> String {
        switch shortUUID(ofKey: key) {
        case "6E40FEC2-B5A3-F393-E0A9-E50E24DCCA9E": return fec(data)
        case "6E40FEC3-B5A3-F393-E0A9-E50E24DCCA9E": return "FE-C command: " + fec(data)
        case "2AD2": return indoorBikeData(data)?.text ?? "too short (\(data.count) bytes)"
        case "2ACD": return treadmillData(data)?.text ?? "too short (\(data.count) bytes)"
        case "2AD4": return range(data, unit: "km/h", scale: 0.01)
        case "2AD5": return range(data, unit: "% incline", scale: 0.1)
        case "2ACC": return features(data)
        case "2AD6": return range(data, unit: "(level, 0.1 units)", scale: 0.1)
        case "2AD8": return range(data, unit: "W", scale: 1)
        case "2AD3": return trainingStatus(data)
        case "2ADA": return machineStatus(data)
        case "2AD9": return controlResponse(data)
        case "2A63": return cyclingPower(data)
        case "2A5B": return csc(data)
        case "2A37": return heartRate(data)
        case "2A5C":
            var r = Reader(data)
            return r.u16().map { String(format: "CSC feature flags 0x%04X", $0) } ?? "too short"
        case "2A65":
            var r = Reader(data)
            return r.u32().map { String(format: "Power feature flags 0x%08X", $0) } ?? "too short"
        case "2A5D":
            return data.first.map { "sensor location \($0)" } ?? "empty"
        case "2A29", "2A24", "2A25", "2A27", "2A26", "2A28":
            let s = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\0", with: "")
            return "\"\(s)\""
        default:
            return printable(data)
        }
    }

    static func printable(_ data: Data) -> String {
        guard data.count >= 2, data.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }) else { return "" }
        return "ASCII \"\(String(decoding: data, as: UTF8.self))\""
    }

    // MARK: Indoor Bike Data

    static func indoorBikeData(_ data: Data) -> BikeDataDecoded? {
        var r = Reader(data)
        guard let rawFlags = r.u16() else { return nil }
        var out = BikeDataDecoded()
        out.flags = UInt16(truncatingIfNeeded: rawFlags)
        out.reservedBitsSet = rawFlags & 0xE000 != 0

        for spec in bikeFields {
            let bitSet = rawFlags & (1 << spec.bit) != 0
            let present = spec.invertedFlag ? !bitSet : bitSet
            guard present else { continue }

            switch spec.kind {
            case .energy:
                guard let total = r.u16(), let perHour = r.u16(), let perMin = r.u8() else {
                    out.truncatedAt = spec.name
                    return out
                }
                if total != 0xFFFF {
                    out.values["energy"] = Double(total)
                    out.parts.append("energy=\(total) kcal")
                } else {
                    out.parts.append("energy=n/a")
                }
                if perHour != 0xFFFF {
                    out.values["energyPerHour"] = Double(perHour)
                    out.parts.append("\(perHour) kcal/h")
                }
                if perMin != 0xFF {
                    out.values["energyPerMin"] = Double(perMin)
                    out.parts.append("\(perMin) kcal/min")
                }
            default:
                let raw: Int?
                switch spec.kind {
                case .u8: raw = r.u8()
                case .u16: raw = r.u16()
                case .s16: raw = r.s16()
                case .u24: raw = r.u24()
                case .energy: raw = nil
                }
                guard let raw else {
                    out.truncatedAt = spec.name
                    return out
                }
                let value = Double(raw) * spec.scale
                out.values[spec.key] = value
                out.parts.append("\(spec.name)=\(g(value))" + (spec.unit.isEmpty ? "" : " " + spec.unit))
            }
        }
        out.extraBytes = r.rest
        return out
    }

    // MARK: Treadmill Data (0x2ACD)

    /// Treadmill Data, FTMS spec 4.9. Bit 0 is "more data" (inverted): speed is present when it is CLEAR.
    /// Keys: speed, avgSpeed, distance, incline, rampAngle, elevGainPos, elevGainNeg, pace (min/km), avgPace,
    /// energy, energyPerHour, energyPerMin, heartRate, met, elapsed, remaining, force, power.
    static func treadmillData(_ data: Data) -> BikeDataDecoded? {
        var r = Reader(data)
        guard let rawFlags = r.u16() else { return nil }
        var out = BikeDataDecoded()
        out.flags = UInt16(truncatingIfNeeded: rawFlags)
        out.reservedBitsSet = rawFlags & 0xE000 != 0

        func set(_ key: String, _ name: String, _ value: Double, _ unit: String) {
            out.values[key] = value
            out.parts.append("\(name)=\(g(value))" + (unit.isEmpty ? "" : " " + unit))
        }
        func truncated(_ field: String) -> BikeDataDecoded { out.truncatedAt = field; return out }
        func has(_ bit: Int) -> Bool { rawFlags & (1 << bit) != 0 }

        if !has(0) {
            guard let v = r.u16() else { return truncated("speed") }
            set("speed", "speed", Double(v) * 0.01, "km/h")
        }
        if has(1) {
            guard let v = r.u16() else { return truncated("avg speed") }
            set("avgSpeed", "avg speed", Double(v) * 0.01, "km/h")
        }
        if has(2) {
            guard let v = r.u24() else { return truncated("distance") }
            set("distance", "distance", Double(v), "m")
        }
        if has(3) {
            guard let inc = r.s16(), let ramp = r.s16() else { return truncated("inclination") }
            if inc == 0x7FFF { out.parts.append("incline=n/a") } else { set("incline", "incline", Double(inc) * 0.1, "%") }
            if ramp == 0x7FFF { out.parts.append("ramp=n/a") } else { set("rampAngle", "ramp angle", Double(ramp) * 0.1, "°") }
        }
        if has(4) {
            guard let up = r.u16(), let down = r.u16() else { return truncated("elevation gain") }
            if up != 0xFFFF { set("elevGainPos", "elev gain +", Double(up) * 0.1, "m") }
            if down != 0xFFFF { set("elevGainNeg", "elev gain -", Double(down) * 0.1, "m") }
        }
        if has(5) {
            guard let v = r.u8() else { return truncated("pace") }
            if v != 0 { set("pace", "pace", Double(v) * 0.1, "min/km") }
        }
        if has(6) {
            guard let v = r.u8() else { return truncated("avg pace") }
            if v != 0 { set("avgPace", "avg pace", Double(v) * 0.1, "min/km") }
        }
        if has(7) {
            guard let total = r.u16(), let perHour = r.u16(), let perMin = r.u8() else { return truncated("energy") }
            if total != 0xFFFF { set("energy", "energy", Double(total), "kcal") } else { out.parts.append("energy=n/a") }
            if perHour != 0xFFFF { set("energyPerHour", "energy/h", Double(perHour), "kcal") }
            if perMin != 0xFF { set("energyPerMin", "energy/min", Double(perMin), "kcal") }
        }
        if has(8) {
            guard let v = r.u8() else { return truncated("heart rate") }
            set("heartRate", "heart rate", Double(v), "bpm")
        }
        if has(9) {
            guard let v = r.u8() else { return truncated("MET") }
            set("met", "MET", Double(v) * 0.1, "")
        }
        if has(10) {
            guard let v = r.u16() else { return truncated("elapsed") }
            set("elapsed", "elapsed", Double(v), "s")
        }
        if has(11) {
            guard let v = r.u16() else { return truncated("remaining") }
            set("remaining", "remaining", Double(v), "s")
        }
        if has(12) {
            guard let force = r.s16(), let power = r.s16() else { return truncated("force / power") }
            if force != 0x7FFF { set("force", "force on belt", Double(force), "N") }
            if power != 0x7FFF { set("power", "power", Double(power), "W") }
        }
        out.extraBytes = r.rest
        return out
    }

    // MARK: Feature, ranges

    static let featureNames: [Int: String] = [
        0: "average speed", 1: "cadence", 2: "total distance", 3: "inclination", 4: "elevation gain",
        5: "pace", 6: "step count", 7: "resistance level", 8: "stride count", 9: "expended energy",
        10: "heart rate", 11: "metabolic equivalent", 12: "elapsed time", 13: "remaining time",
        14: "power measurement", 15: "force on belt / power output", 16: "user data retention"
    ]

    static let targetNames: [Int: String] = [
        0: "target speed", 1: "target inclination", 2: "target RESISTANCE", 3: "target POWER (ERG)",
        4: "target heart rate", 5: "target energy", 6: "target steps", 7: "target strides",
        8: "target distance", 9: "target time", 10: "target time (2 HR zones)", 11: "target time (3 HR zones)",
        12: "target time (5 HR zones)", 13: "indoor bike SIMULATION", 14: "wheel circumference",
        15: "spin down", 16: "target cadence"
    ]

    static func features(_ data: Data) -> String {
        var r = Reader(data)
        guard let f = r.u32(), let t = r.u32() else { return "too short (\(data.count) bytes)" }
        func names(_ value: Int, _ table: [Int: String]) -> String {
            let list = table.keys.sorted().filter { value & (1 << $0) != 0 }.compactMap { table[$0] }
            return list.isEmpty ? "-" : list.joined(separator: ", ")
        }
        return String(format: "features 0x%08X, targets 0x%08X", f, t)
            + " → measures: " + names(f, featureNames) + " | controls: " + names(t, targetNames)
    }

    static func range(_ data: Data, unit: String, scale: Double) -> String {
        var r = Reader(data)
        guard let lo = r.s16(), let hi = r.s16(), let step = r.u16() else { return "too short (\(data.count) bytes)" }
        return "min \(g(Double(lo) * scale)) / max \(g(Double(hi) * scale)) / step \(g(Double(step) * scale)) \(unit)"
            + "  (raw \(lo), \(hi), \(step))"
    }

    // MARK: Status & control point

    static let controlOpNames: [UInt8: String] = [
        0x00: "request control", 0x01: "reset", 0x02: "set target speed", 0x03: "set target inclination",
        0x04: "set target resistance", 0x05: "set target power", 0x06: "set target heart rate",
        0x07: "start/resume", 0x08: "stop/pause", 0x11: "set simulation parameters",
        0x12: "set wheel circumference", 0x13: "spin down control", 0x14: "set target cadence"
    ]

    static let controlResultNames: [UInt8: String] = [
        0x01: "SUCCESS", 0x02: "NOT SUPPORTED", 0x03: "INVALID PARAMETER",
        0x04: "OPERATION FAILED", 0x05: "CONTROL NOT PERMITTED"
    ]

    static func controlResponse(_ data: Data) -> String {
        let b = [UInt8](data)
        guard b.count >= 3, b[0] == 0x80 else { return "(not a control point response)" }
        let op = controlOpNames[b[1]] ?? String(format: "opcode 0x%02X", b[1])
        let result = controlResultNames[b[2]] ?? "result \(b[2])"
        var s = "response to \(op): \(result)"
        if b.count > 3 { s += " (params: \(Hex.string(Array(b[3...]))))" }
        return s
    }

    static func machineStatus(_ data: Data) -> String {
        var r = Reader(data)
        guard let op = r.u8() else { return "empty" }
        switch op {
        case 0x01: return "reset"
        case 0x02:
            let p = r.u8()
            return "stopped/paused by user" + (p == 1 ? " (stop)" : p == 2 ? " (pause)" : "")
        case 0x03: return "stopped by safety key"
        case 0x04: return "started/resumed by user"
        case 0x05:
            if let v = r.u16() { return "target speed changed to \(g(Double(v) * 0.01)) km/h (raw \(v))" }
        case 0x06:
            if let v = r.s16() { return "target inclination changed to \(g(Double(v) * 0.1)) % (raw \(v))" }
        case 0x07:
            if let v = r.u8() { return "target resistance changed to \(g(Double(v) * 0.1)) (raw \(v))" }
        case 0x08:
            if let v = r.s16() { return "target power changed to \(v) W" }
        case 0x12: return "simulation parameters changed"
        case 0xFF: return "control permission lost"
        default: break
        }
        return String(format: "status opcode 0x%02X", op)
    }

    static func trainingStatus(_ data: Data) -> String {
        var r = Reader(data)
        guard let flags = r.u8(), let status = r.u8() else { return "too short (\(data.count) bytes)" }
        let names = [0: "other", 1: "idle", 2: "warming up", 3: "low intensity interval", 4: "high intensity interval",
                     5: "recovery interval", 6: "isometric", 7: "heart rate too low", 8: "heart rate too high",
                     9: "hand cranking", 10: "aerobic", 11: "anaerobic", 12: "cool down", 13: "manual mode"]
        return String(format: "flags 0x%02X", flags) + " → " + (names[status] ?? "status \(status)")
    }

    // MARK: Standard sensor characteristics

    static func cyclingPower(_ data: Data) -> String {
        var r = Reader(data)
        guard let flags = r.u16(), let power = r.s16() else { return "too short" }
        return String(format: "flags 0x%04X", flags) + " → power=\(power) W"
    }

    static func csc(_ data: Data) -> String {
        var r = Reader(data)
        guard let flags = r.u8() else { return "empty" }
        var parts = [String(format: "flags 0x%02X", flags)]
        if flags & 0x01 != 0, let revs = r.u32(), let t = r.u16() { parts.append("wheel revs=\(revs) t=\(t)") }
        if flags & 0x02 != 0, let revs = r.u16(), let t = r.u16() { parts.append("crank revs=\(revs) t=\(t) (1/1024 s)") }
        return parts.joined(separator: " → ")
    }

    static func heartRate(_ data: Data) -> String {
        var r = Reader(data)
        guard let flags = r.u8() else { return "empty" }
        let value = flags & 0x01 == 0 ? r.u8() : r.u16()
        return value.map { "heart rate=\($0) bpm" } ?? "too short"
    }
}
