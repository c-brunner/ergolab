// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Tacx "FE-C over BLE": ANT+ FE-C messages carried by a vendor Bluetooth service. The Tacx NEO 2T and other older Tacx
/// trainers have no FTMS and are controlled only this way (ARCHITECTURE.md 4.3).
///
/// Every message has 13 bytes: `A4 09 <type> 05`, an 8 byte data page (its first byte is the page number) and a checksum.
public enum FEC {
    public static let service = "6E40FEC1-B5A3-F393-E0A9-E50E24DCCA9E"
    /// Trainer to app (notify).
    public static let notifyCharacteristic = "6E40FEC2-B5A3-F393-E0A9-E50E24DCCA9E"
    /// App to trainer (write).
    public static let writeCharacteristic = "6E40FEC3-B5A3-F393-E0A9-E50E24DCCA9E"

    /// What the app uses on such a trainer. The protocol has no feature list like FTMS 0x2ACC. Target resistance stays off,
    /// because it would let the ride steer the power by resistance level, with a model made for another bike.
    public static let features: FTMS.MachineFeatures = {
        var f = FTMS.MachineFeatures()
        f.cadence = true
        f.powerMeasurement = true
        f.targetPower = true
        f.simulation = true
        return f
    }()

    // MARK: Commands

    /// A complete message around one 8 byte data page.
    static func message(page: [UInt8]) -> Data {
        var bytes: [UInt8] = [0xA4, 0x09, 0x4F, 0x05]           // sync, length, acknowledged data, channel
        bytes += page
        bytes.append(bytes.reduce(0, ^))                        // ANT checksum: XOR of everything before it
        return Data(bytes)
    }

    /// Page 49, ERG mode: the trainer holds this power (0.25 W units, at most 4000 W).
    public static func targetPower(_ watts: Int) -> Data {
        let raw = watts.clamped(to: 0...4000) * 4
        return message(page: [0x31, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, UInt8(raw & 0xFF), UInt8(raw >> 8)])
    }

    /// Page 48, a constant braking force in 0.5 % of the trainer's maximum (0...200). One step is about 1 N on a NEO, so
    /// the app's resistance levels 0...80 are sent as they are: 20 is roughly 170 W at 30 km/h.
    public static func basicResistance(_ halfPercent: Int) -> Data {
        message(page: [0x30, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, UInt8(halfPercent.clamped(to: 0...200))])
    }

    /// Page 51, simulated slope in percent (0.01 % units, offset 200 %), with the trainer's default rolling resistance.
    public static func trackResistance(gradePercent: Double) -> Data {
        let raw = Int(((gradePercent.clamped(to: -200...200) + 200) * 100).rounded())
        return message(page: [0x33, 0xFF, 0xFF, 0xFF, 0xFF, UInt8(raw & 0xFF), UInt8(raw >> 8), 0xFF])
    }

    /// Page 55, the rider's weight (0.01 kg), which a trainer needs to simulate a slope with the right inertia. The bike's
    /// weight, wheel size and gear ratio are sent as "not set".
    public static func userConfiguration(weightKg: Double) -> Data {
        let raw = Int((weightKg.clamped(to: 20...300) * 100).rounded())
        return message(page: [0x37, UInt8(raw & 0xFF), UInt8(raw >> 8), 0xFF, 0xFF, 0xFF, 0xFF, 0x00])
    }

    /// The FE-C form of a control-point command, `nil` when there is none. FE-C has no start, pause or stop: pausing and
    /// stopping release the trainer to a flat road, so it does not go on holding the last target power.
    public static func message(for command: FTMS.ControlPoint) -> Data? {
        switch command {
        case .setTargetPower(let watts): targetPower(watts)
        case .setSimulation(let grade): trackResistance(gradePercent: grade)
        case .pause, .stop: trackResistance(gradePercent: 0)
        default: nil
        }
    }

    // MARK: Data

    /// Whether the trainer reaches the target power (page 25).
    public enum TargetPowerStatus: Int, Sendable {
        case onTargetOrNone, speedTooLow, speedTooHigh, limitReached
    }

    /// Collects the live values: speed and heart rate come on page 16, power and cadence on page 25, in turns.
    ///
    /// The distance is left out (a one-byte counter that wraps every 256 m); the ride adds it up from the speed.
    /// The checksum is not verified: Bluetooth already protects the packet.
    public struct Decoder: Sendable {
        public private(set) var sample = BikeSample()
        public private(set) var targetPowerStatus = TargetPowerStatus.onTargetOrNone

        public init() {}

        /// Returns the merged values when the message carried live data, `nil` for anything else.
        public mutating func update(_ data: Data) -> BikeSample? {
            let b = [UInt8](data)
            guard b.count >= 12, b[0] == 0xA4, b[1] == 0x09 else { return nil }
            let page = Array(b[4..<12])
            switch page[0] {
            case 16:                                            // general FE data
                let speed = Int(page[4]) | Int(page[5]) << 8    // 0.001 m/s
                sample.speedKmh = speed == 0xFFFF ? nil : Double(speed) * 0.0036
                sample.heartRate = page[6] == 0 || page[6] == 0xFF ? nil : Int(page[6])
            case 25:                                            // trainer data
                sample.cadenceRpm = page[2] == 0xFF ? nil : Double(page[2])
                let power = Int(page[5]) | Int(page[6] & 0x0F) << 8
                sample.powerWatts = power == 0xFFF ? nil : power
                targetPowerStatus = TargetPowerStatus(rawValue: Int(page[7] & 0x03)) ?? .onTargetOrNone
            default:
                return nil
            }
            return sample
        }
    }

    /// Whether a scanned device is a machine the app can use: it advertises FTMS or the Tacx service, or it is a Tacx by
    /// name (not every firmware is known to put the service into its advertisement).
    public static func isMachine(name: String?, advertisedServices: [String]) -> Bool {
        let services = advertisedServices.map { $0.uppercased() }
        return services.contains(BLE.ftmsService) || services.contains(service)
            || (name ?? "").uppercased().hasPrefix("TACX")
    }
}
