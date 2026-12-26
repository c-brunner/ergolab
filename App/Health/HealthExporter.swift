// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import HealthKit
import ErgoLabKit

/// Saves a ride to Apple Health as an indoor cycling workout (or an indoor run for treadmill rides) with power, cadence, speed,
/// distance, heart rate and energy.
///
/// Samples are averaged into 5-second windows (3600 one-second samples per hour would bloat Health).
/// The builder calls are `beginCollection(at:)`, `add(_:completion:)` (wrapped), `endCollection(at:)` and `finishWorkout()`;
/// if your SDK names them differently, only this file needs adjusting. Not yet tested on a device.
enum HealthExporter {
    enum Failure: LocalizedError {
        case unavailable, notAuthorised
        var errorDescription: String? {
            switch self {
            case .unavailable: "Health data is not available on this device."
            case .notAuthorised: "Allow ErgoLab to write workouts in the Health app (Sharing → Apps)."
            }
        }
    }

    static var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    static func save(_ ride: RideRecording) async throws {
        guard isAvailable else { throw Failure.unavailable }
        let store = HKHealthStore()

        let running = ride.sport == .running
        let power = HKQuantityType(.cyclingPower)
        let cadence = HKQuantityType(.cyclingCadence)
        let speed = HKQuantityType(running ? .runningSpeed : .cyclingSpeed)
        let distance = HKQuantityType(running ? .distanceWalkingRunning : .distanceCycling)
        let heartRate = HKQuantityType(.heartRate)
        let energy = HKQuantityType(.activeEnergyBurned)
        let workoutType = HKObjectType.workoutType()

        try await store.requestAuthorization(
            toShare: running ? [workoutType, speed, distance, heartRate, energy]
                             : [workoutType, power, cadence, speed, distance, heartRate, energy],
            read: [])
        guard store.authorizationStatus(for: workoutType) == .sharingAuthorized else { throw Failure.notAuthorised }

        let config = HKWorkoutConfiguration()
        config.activityType = running ? .running : .cycling
        config.locationType = .indoor
        let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())

        let samples = ride.samples
        let start = ride.start
        let end = start.addingTimeInterval(Double(samples.count))

        try await builder.beginCollection(at: start)

        let perMinute = HKUnit.count().unitDivided(by: .minute())
        let metersPerSecond = HKUnit.meter().unitDivided(by: .second())
        var out: [HKSample] = []

        var lastDistance = 0.0
        for i in stride(from: 0, to: samples.count, by: 5) {
            let window = samples[i..<min(i + 5, samples.count)]
            let ws = start.addingTimeInterval(Double(i))
            let we = start.addingTimeInterval(Double(i + window.count))

            func avg(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }
            func add(_ type: HKQuantityType, _ unit: HKUnit, _ value: Double?) {
                guard let value else { return }
                out.append(HKQuantitySample(type: type, quantity: HKQuantity(unit: unit, doubleValue: value), start: ws, end: we))
            }

            if !running {
                add(power, .watt(), avg(window.compactMap { $0.power.map(Double.init) }))
                add(cadence, perMinute, avg(window.compactMap { $0.cadence.map(Double.init) }))
            }
            add(heartRate, perMinute, avg(window.compactMap { $0.heartRate.map(Double.init) }))
            let speeds = window.compactMap { $0.speedKmh.map { $0 / 3.6 } }
            add(speed, metersPerSecond, avg(speeds))
            if let reached = window.last?.distanceMeters {                         // distance recorded with the ride
                if reached > lastDistance { add(distance, .meter(), reached - lastDistance) }
                lastDistance = max(lastDistance, reached)
            } else if !speeds.isEmpty {
                add(distance, .meter(), speeds.reduce(0, +))                       // 1 Hz: Σ m/s = metres
            }
        }

        if ride.calories > 0 {
            out.append(HKQuantitySample(type: energy,
                                        quantity: HKQuantity(unit: .kilocalorie(), doubleValue: Double(ride.calories)),
                                        start: start, end: end))
        }

        // `add(_:completion:)` has no async variant in the SDK, so wrap the completion handler.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            builder.add(out) { success, error in
                if let error { continuation.resume(throwing: error) }
                else if !success { continuation.resume(throwing: Failure.unavailable) }
                else { continuation.resume() }
            }
        }
        let climbed = ride.elevation.ascent
        if running, climbed >= 1 {
            let metadata: [String: Any] = [HKMetadataKeyElevationAscended: HKQuantity(unit: .meter(), doubleValue: climbed)]
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                builder.addMetadata(metadata) { success, error in
                    if let error { continuation.resume(throwing: error) }
                    else if !success { continuation.resume(throwing: Failure.unavailable) }
                    else { continuation.resume() }
                }
            }
        }
        try await builder.endCollection(at: end)
        _ = try await builder.finishWorkout()
    }
}
