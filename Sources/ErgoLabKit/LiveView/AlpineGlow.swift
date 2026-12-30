// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd

/// The glow of high mountains when the sun is on the horizon: the valley lies in the shade already (or still), the faces up there that look towards
/// the sun turn pink. It is painted into the colours of the ground (`GroundBaker`), so all levels of the terrain and the grass agree.
public enum AlpineGlow {
    /// Linear light of the glow at its strongest, on a face that looks straight at the sun.
    static let colour = SIMD3<Float>(1.25, 0.46, 0.34)
    /// Between these heights (m) the ground begins to count as high.
    static let low: Float = 1300, high: Float = 2300
    private static let earthRadius = 6_371_000.0

    /// How strong the hour is: from a sun 7 degrees over the horizon, full at 1.5, gone when it is 3.5 below it.
    static func hour(sunElevation: Double) -> Float { smoothstep(7, 1.5, Float(sunElevation)) * smoothstep(-3.5, -1.2, Float(sunElevation)) }

    /// How high the shadow of the earth reaches when the sun is below the horizon (the air bends its light by about half a degree).
    static func shadowHeight(sunElevation: Double) -> Double {
        let below = max(-(sunElevation + 0.55), 0) * .pi / 180
        return earthRadius * (1 / cos(below) - 1)
    }

    /// The glow at a height, 0 ... 1, before the direction of the face counts.
    public static func amount(altitude: Float, sunElevation: Double, sky: SkyConditions) -> Float {
        guard sky.sunVisibility > 0.3, !sky.hasObjectHaze else { return 0 }
        let hour = hour(sunElevation: sunElevation)
        guard hour > 0 else { return 0 }
        let edge = Float(shadowHeight(sunElevation: sunElevation))
        let lit = edge > 1 ? smoothstep(edge - 400, edge + 600, altitude) : 1
        return hour * lit * smoothstep(low, high, altitude) * Float(sky.sunVisibility)
    }
}
