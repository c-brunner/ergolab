// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

// DIRCON ("Direct Connect", the Wahoo protocol some trainers and treadmills use for Zwift and others):
// the Bluetooth GATT table of a fitness machine served over a TCP connection on the local network.
// NordicFTMS (github.com/mikepugh/NordicFTMS) offers a NordicTrack treadmill this way as "KICKR RUN <id>".
//
// The byte layout and the code numbers are facts of the protocol, known from open-source implementations (qdomyos-zwift,
// SmartSpin2k, DirCon); this implementation is written for this project and shares no code with them. The
// NordicFTMS page only documents the service name, not the frames. The tracer therefore logs every frame as hex.
//
// This file uses Foundation only. It is also built by the Swift package (target `DirconProtocol`) so that
// `swift test` checks the framing.

enum Dircon {
    /// Bonjour service type the machine advertises.
    static let serviceType = "_wahoo-fitness-tnp._tcp"
    /// TCP port the machines listen on (also the port in the Bonjour record).
    static let defaultPort: UInt16 = 36866
    static let headerLength = 6
    static let protocolVersion: UInt8 = 1

    /// The message identifiers (byte 1 of the header).
    enum MessageID: UInt8, CaseIterable {
        case discoverServices = 0x01
        case discoverCharacteristics = 0x02
        case readCharacteristic = 0x03
        case writeCharacteristic = 0x04
        case enableNotifications = 0x05
        /// Sent by the machine without a request: a notification or indication of a characteristic.
        case notification = 0x06

        var title: String {
            switch self {
            case .discoverServices: "discover services"
            case .discoverCharacteristics: "discover characteristics"
            case .readCharacteristic: "read characteristic"
            case .writeCharacteristic: "write characteristic"
            case .enableNotifications: "enable notifications"
            case .notification: "notification"
            }
        }
    }

    static func name(ofIdentifier raw: UInt8) -> String {
        MessageID(rawValue: raw)?.title ?? String(format: "unknown message 0x%02X", raw)
    }

    /// The response codes (byte 3 of the header; 0 in requests).
    static let responseCodeNames: [UInt8: String] = [
        0: "ok", 1: "message type unknown", 2: "internal error", 3: "no such service",
        4: "no such characteristic", 5: "not allowed for this characteristic",
        6: "write was rejected", 7: "protocol version unknown"
    ]

    static func name(ofResponseCode raw: UInt8) -> String {
        responseCodeNames[raw] ?? "response code \(raw)"
    }

    /// Characteristic property bits in the answer to "discover characteristics".
    static let propertyRead: UInt8 = 0x01
    static let propertyWrite: UInt8 = 0x02
    static let propertyNotify: UInt8 = 0x04
    static let propertyIndicate: UInt8 = 0x08

    static func propertiesText(_ p: UInt8) -> String {
        var parts: [String] = []
        if p & propertyRead != 0 { parts.append("read") }
        if p & propertyWrite != 0 { parts.append("write") }
        if p & propertyNotify != 0 { parts.append("notify") }
        if p & propertyIndicate != 0 { parts.append("indicate") }
        return parts.isEmpty ? String(format: "0x%02X", p) : parts.joined(separator: ", ")
    }
}

// MARK: - Frames

/// One message: a 6 byte header (version, identifier, sequence number, response code, payload length as big endian
/// u16) followed by the payload.
struct DirconFrame: Equatable {
    var version: UInt8 = Dircon.protocolVersion
    var identifier: UInt8
    var sequence: UInt8
    var responseCode: UInt8 = 0
    var payload = Data()

    func encoded() -> Data {
        let length = UInt16(clamping: payload.count)
        var data = Data([version, identifier, sequence, responseCode, UInt8(length >> 8), UInt8(length & 0xFF)])
        data.append(payload.prefix(Int(length)))
        return data
    }

    var isSuccess: Bool { responseCode == 0 }

    /// A readable one-line description for the log.
    var summary: String {
        var s = "\(Dircon.name(ofIdentifier: identifier)) #\(sequence)"
        if responseCode != 0 { s += ", " + Dircon.name(ofResponseCode: responseCode).uppercased() }
        if version != Dircon.protocolVersion { s += ", version \(version)" }
        return s
    }
}

/// Cuts the TCP byte stream into frames (a frame can arrive in pieces, and several can arrive together).
struct DirconStreamParser {
    private var buffer = Data()

    mutating func feed(_ data: Data) -> [DirconFrame] {
        buffer.append(data)
        var frames: [DirconFrame] = []
        while buffer.count >= Dircon.headerLength {
            let b = [UInt8](buffer.prefix(Dircon.headerLength))
            let length = Int(b[4]) << 8 | Int(b[5])
            guard buffer.count >= Dircon.headerLength + length else { break }
            let payload = Data(buffer.dropFirst(Dircon.headerLength).prefix(length))
            frames.append(DirconFrame(version: b[0], identifier: b[1], sequence: b[2], responseCode: b[3], payload: payload))
            buffer = Data(buffer.dropFirst(Dircon.headerLength + length))
        }
        return frames
    }

    /// Bytes waiting for the rest of their frame.
    var pendingBytes: Int { buffer.count }
}

// MARK: - UUIDs

/// UUIDs travel as 16 bytes, big endian, in the Bluetooth base form `0000XXXX-0000-1000-8000-00805F9B34FB`.
enum DirconUUID {
    private static let baseTail: [UInt8] = [0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0x80, 0x5F, 0x9B, 0x34, 0xFB]

    static func bytes(short: UInt16) -> Data {
        Data([0x00, 0x00, UInt8(short >> 8), UInt8(short & 0xFF)] + baseTail)
    }

    /// The 16 bit value of a base-form UUID (or of a plain 2 byte value).
    static func short(of data: Data) -> UInt16? {
        let b = [UInt8](data)
        if b.count == 2 { return UInt16(b[0]) << 8 | UInt16(b[1]) }
        guard b.count == 16, b[0] == 0, b[1] == 0, Array(b[4...]) == baseTail else { return nil }
        return UInt16(b[2]) << 8 | UInt16(b[3])
    }

    /// "2AD9" for a base-form UUID, else the full form.
    static func display(_ data: Data) -> String {
        if let s = short(of: data) { return String(format: "%04X", s) }
        let h = data.map { String(format: "%02X", $0) }.joined()
        guard h.count == 32 else { return h }
        let c = Array(h)
        func part(_ a: Int, _ b: Int) -> String { String(c[a..<b]) }
        return [part(0, 8), part(8, 12), part(12, 16), part(16, 20), part(20, 32)].joined(separator: "-")
    }
}

// MARK: - Requests and answers

enum DirconRequest {
    static func discoverServices(sequence: UInt8) -> DirconFrame {
        DirconFrame(identifier: Dircon.MessageID.discoverServices.rawValue, sequence: sequence)
    }

    static func discoverCharacteristics(service: UInt16, sequence: UInt8) -> DirconFrame {
        DirconFrame(identifier: Dircon.MessageID.discoverCharacteristics.rawValue, sequence: sequence,
                    payload: DirconUUID.bytes(short: service))
    }

    static func read(characteristic: UInt16, sequence: UInt8) -> DirconFrame {
        DirconFrame(identifier: Dircon.MessageID.readCharacteristic.rawValue, sequence: sequence,
                    payload: DirconUUID.bytes(short: characteristic))
    }

    static func write(characteristic: UInt16, value: [UInt8], sequence: UInt8) -> DirconFrame {
        DirconFrame(identifier: Dircon.MessageID.writeCharacteristic.rawValue, sequence: sequence,
                    payload: DirconUUID.bytes(short: characteristic) + Data(value))
    }

    static func enableNotifications(characteristic: UInt16, on: Bool, sequence: UInt8) -> DirconFrame {
        DirconFrame(identifier: Dircon.MessageID.enableNotifications.rawValue, sequence: sequence,
                    payload: DirconUUID.bytes(short: characteristic) + Data([on ? 1 : 0]))
    }
}

enum DirconAnswer {
    /// The answer to "discover services": a list of 16 byte UUIDs.
    static func services(_ payload: Data) -> [Data] {
        stride(from: 0, to: payload.count - 15, by: 16).map { Data(payload.dropFirst($0).prefix(16)) }
    }

    /// The answer to "discover characteristics": the service UUID, then per characteristic its UUID and one property byte.
    static func characteristics(_ payload: Data) -> (service: Data, items: [(uuid: Data, properties: UInt8)])? {
        guard payload.count >= 16 else { return nil }
        let service = Data(payload.prefix(16))
        let rest = Data(payload.dropFirst(16))
        let items = stride(from: 0, to: rest.count - 16, by: 17).map { i -> (uuid: Data, properties: UInt8) in
            (Data(rest.dropFirst(i).prefix(16)), rest[rest.startIndex + i + 16])
        }
        return (service, items)
    }

    /// A characteristic UUID followed by data: the answer to a read, and the payload of a notification.
    static func value(_ payload: Data) -> (uuid: Data, value: Data)? {
        guard payload.count >= 16 else { return nil }
        return (Data(payload.prefix(16)), Data(payload.dropFirst(16)))
    }
}
