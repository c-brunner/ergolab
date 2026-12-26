// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Measured on the R-Q002 (24 Nov 2026): `le16Level` is the one it follows (`04 14 00` = level 20, `04 23 00` = 35);
/// 0.1-unit values and one-byte writes made it jump to its maximum, big endian to 0.
///
/// The ways a bike may expect the "set target resistance" value (FTMS op code 0x04) to be written.
/// The standard says one byte in 0.1 units, but the R-Q002 (range 0...800 raw) answers every command
/// with SUCCESS and then jumps to its maximum whatever is sent in the usual forms, so the app can try
/// the alternatives against the real bike (`MachineConnection.calibrateResistance`) and remember the one
/// that makes the reported level follow.
public enum ResistanceEncoding: String, CaseIterable, Codable, Sendable {
    case le16Level      // 04 lo hi, value = level (default; what the R-Q002 follows)
    case le16Raw        // 04 lo hi, value = level × 5 (0.1 units, two bytes, little endian)
    case be16Raw        // 04 hi lo
    case oneByteRaw     // 04 v, value = level × 5 (the standard form, at most 25.5)
    case be16Level      // 04 hi lo, value = level
    case oneByteLevel   // 04 v, value = level

    public var label: String {
        switch self {
        case .le16Raw: "16 bit, 0.1 units"
        case .be16Raw: "16 bit big endian, 0.1 units"
        case .oneByteRaw: "8 bit, 0.1 units"
        case .le16Level: "16 bit, level units"
        case .be16Level: "16 bit big endian, level units"
        case .oneByteLevel: "8 bit, level units"
        }
    }

    public static let rawPerLevel = 5

    /// The complete control-point payload for the given level (reported scale, R-Q002: 1...80).
    public func payload(level: Int) -> Data {
        let l = max(0, level)
        let value: Int
        switch self {
        case .le16Raw, .be16Raw, .oneByteRaw: value = l * Self.rawPerLevel
        default: value = l
        }
        let v = min(value, 0xFFFF)
        switch self {
        case .le16Raw, .le16Level: return Data([0x04, UInt8(v & 0xFF), UInt8(v >> 8)])
        case .be16Raw, .be16Level: return Data([0x04, UInt8(v >> 8), UInt8(v & 0xFF)])
        case .oneByteRaw, .oneByteLevel: return Data([0x04, UInt8(min(v, 255))])
        }
    }
}
