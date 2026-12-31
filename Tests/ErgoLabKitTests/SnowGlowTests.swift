// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import simd
import Testing
@testable import ErgoLabKit

/// Works out what a graph of shader nodes gives, for the few kinds of nodes in `SnowGlow`.
struct NodeCalculator {
    typealias V = SIMD3<Float>
    var values: [String: V]
    private var inputs: [String: [String: String]] = [:], kinds: [String: String] = [:]

    init(_ b: ReflectionGraph.Builder, values: [String: V]) {
        self.values = values
        for text in b.nodes {
            var name = "", own: [String: String] = [:], kind = ""
            for line in text.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                if line.hasPrefix("def Shader") { name = "\(b.root)/" + line.split(separator: "\"")[1] }
                if line.contains("info:id") { kind = String(line.split(separator: "\"")[1]) }
                guard let mark = line.range(of: " inputs:"), let equals = line.range(of: " = ") else { continue }
                own[String(line[mark.upperBound..<equals.lowerBound]).replacingOccurrences(of: ".connect", with: "")] = String(line[equals.upperBound...])
            }
            inputs[name] = own
            kinds[name] = kind
        }
    }

    mutating func value(_ path: String) -> V {
        if let known = values[path] { return known }
        let dot = path.lastIndex(of: ".")!, node = String(path[..<dot]), output = String(path[path.index(dot, offsetBy: 9)...])
        guard let own = inputs[node], let kind = kinds[node] else { Issue.record("unknown: \(path)"); return .zero }
        func number(_ v: Float) -> V { V(repeating: v) }
        func input(_ name: String) -> V {
            guard let text = own[name] else { Issue.record("no \(name) in \(kind)"); return .zero }
            if text.hasPrefix("<") { return value(String(text.dropFirst().dropLast())) }
            let parts = text.trimmingCharacters(in: ["(", ")"]).split(separator: ",").compactMap { Float($0.trimmingCharacters(in: .whitespaces)) }
            return parts.count == 3 ? V(parts[0], parts[1], parts[2]) : number(parts[0])
        }
        let result: V
        switch kind {
        case "ND_multiply_float", "ND_multiply_vector3", "ND_multiply_color3", "ND_multiply_vector3FA", "ND_multiply_color3FA": result = input("in1") * input("in2")
        case "ND_add_float", "ND_add_vector3", "ND_add_color3": result = input("in1") + input("in2")
        case "ND_subtract_float", "ND_subtract_color3": result = input("in1") - input("in2")
        case "ND_divide_float": result = input("in1") / input("in2")
        case "ND_max_float", "ND_max_color3FA": result = simd_max(input("in1"), input("in2"))
        case "ND_clamp_float": result = simd_min(simd_max(input("in"), input("low")), input("high"))
        case "ND_power_float", "ND_power_vector3FA": let v = input("in1"), e = input("in2").x; result = V(pow(v.x, e), pow(v.y, e), pow(v.z, e))
        case "ND_smoothstep_float": let low = input("low"), t = simd_min(simd_max((input("in") - low) / (input("high") - low), .zero), .one); result = t * t * (3 - 2 * t)
        case "ND_combine3_vector3", "ND_combine3_color3": result = V(input("in1").x, input("in2").x, input("in3").x)
        case "ND_separate3_vector3": let v = input("in"); result = number(output == "outx" ? v.x : output == "outy" ? v.y : v.z)
        case "ND_convert_color3_vector3", "ND_convert_vector3_color3": result = input("in")
        case "ND_normalize_vector3": result = simd_normalize(input("in"))
        case "ND_dotproduct_vector3": result = number(simd_dot(input("in1"), input("in2")))
        case "ND_mix_color3": let t = input("mix").x; result = input("bg") * (1 - t) + input("fg") * t
        case "ND_constant_float": result = input("value")
        case "ND_sin_float": result = number(sin(input("in").x))
        default: Issue.record("unknown node \(kind)"); result = .zero
        }
        values[path] = result
        return result
    }
}

@Suite struct SnowGlowTests {
    typealias V = SIMD3<Float>
    static let root = "/Root/X"
    static func environment(_ hour: Double, _ season: LiveSeasonSetting = .winter, _ weather: WeatherChoice = .clear) -> LiveEnvironment {
        LiveEnvironment(setting: season, time: .custom, customHour: hour, latitude: 47, weather: weather)
    }
    static func linear(_ c: V) -> V { V(pow(c.x, 2.2), pow(c.y, 2.2), pow(c.z, 2.2)) }
    static func light(_ c: V) -> Float { simd_dot(c, V(0.2126, 0.7152, 0.0722)) }
    /// A colour of the ground (sRGB numbers) in the picture of `GroundBaker`, with `sun` 0 ... 1 of the direct light.
    static func baked(_ albedo: V, _ e: LiveEnvironment, sun: Float) -> V {
        let snow = SnowGlow.levels(e)
        return simd_min(albedo / rgb(240, 244, 250) * (snow.shade + snow.sun * sun), .one)
    }
    /// The inputs as the app sets them; the eye 1.7 m above the ground, `away` metres off; `turn`: 1 looks towards the sun, -1 away from it.
    static func values(_ e: LiveEnvironment, altitude: Float = 2600, away: Float = 20, turn: Float = 1, at spot: V = .zero, bare: Float = 0.1, roadLight: Float = 1) -> [String: V] {
        let sun = e.sunDirection, strength = SunLight.strength(elevation: e.sunElevation) * e.sky.sunVisibility, snow = SnowGlow.levels(e)
        let flat = simd_normalize(V(sun.x, 0, sun.z)) * turn * away
        func n(_ v: Float) -> V { V(repeating: v) }
        func path(_ i: SurfaceFinish.Input) -> String { "\(root).inputs:\(i.rawValue)" }
        return ["x": n(spot.x + flat.x), "y": n(altitude), "z": n(spot.z + flat.z), "ex": n(spot.x), "ey": n(altitude + 1.7), "ez": n(spot.z), "away": n(away), "grass": n(bare), "none": n(0), "glow": n(0.6),
                path(.finishSun): sun, path(.finishLight): linear(SunLight.color(elevation: e.sunElevation) * strength), path(.finishSnowShade): snow.shade, path(.finishSnowSun): snow.sun,
                path(.finishSnowFrom): n(SnowGlow.lowest(e)), "\(root).inputs:light": n(roadLight)]
    }
    static func place(_ kind: SurfaceFinish.Place.Kind) -> SurfaceFinish.Place {
        .init(kind: kind, world: ("x", "y", "z"), eye: ("ex", "ey", "ez"), away: "away", grass: "grass", loose: "none", rockEast: "none", rockNorth: "none", root: root)
    }
    static func shown(_ colour: V, _ values: [String: V], kind: SurfaceFinish.Place.Kind = .ground) -> V {
        var b = ReflectionGraph.Builder(root: root), values = values
        values["colour"] = colour
        let out = SnowGlow.colour(&b, "colour", normal: nil, at: place(kind))
        var calculator = NodeCalculator(b, values: values)
        return calculator.value(out)
    }
    static let snow = rgb(240, 244, 250)
    /// Places all over a field of drifts.
    static let field = (0..<400).map { V(Float($0 % 20) * 11.3 - 400, 0, Float($0 / 20) * 13.1 + 1200) }

    @Test func theLevelsAreThoseOfTheGroundPicture() {
        for hour in [9.0, 12] {
            let e = Self.environment(hour), size = 64
            func bake(_ slope: Float) -> V {
                let heights = (0..<size * size).map { 3300 + Float($0 % size) * slope }
                let pixels = GroundBaker.bake(heights: heights, size: size, settings: .init(environment: e, metersPerPixel: 10, noiseOriginX: 0, noiseOriginY: 0, noiseStep: 10, haze: 0))
                return V((0..<3).map { c in Float((0..<size * size).reduce(0) { $0 + Int(pixels[$1 * 4 + c]) }) / Float(size * size * 255) })
            }
            let level = Self.baked(Self.snow, e, sun: e.sunDirection.y), seen = bake(0)
            #expect(simd_reduce_max(simd_abs(level - seen)) < 0.03, "\(hour): \(level) \(seen)")
        }
    }

    @Test func shadeIsBlueAndNotDarker() {
        for hour in [9.0, 12, 15.5] {
            let e = Self.environment(hour), before = Self.linear(Self.baked(Self.snow, e, sun: 0)), after = Self.shown(before, Self.values(e))
            #expect(after.z / after.x > before.z / before.x * 1.2, "\(hour)")
            #expect(Self.light(after) >= Self.light(before) && Self.light(after) < Self.light(before) * 1.12)
        }
    }

    @Test func snowInTheSunKeepsItsBrightness() {
        let e = Self.environment(12), before = Self.linear(Self.baked(Self.snow, e, sun: e.sunDirection.y))
        let seen = Self.field.map { Self.shown(before, Self.values(e, turn: -1, at: $0)) }
        let mean = seen.reduce(.zero, +) / Float(seen.count)
        #expect(simd_length(mean - before) < 0.02 * simd_length(before) && Self.light(mean) > Self.light(before) * 0.995)
        // Drifts: warm and lighter towards the sun, blue behind.
        let sorted = seen.sorted { Self.light($0) < Self.light($1) }, back = sorted[20], front = sorted[380]
        #expect(front.x / front.z > before.x / before.z * 1.01 && back.x / back.z < before.x / before.z * 0.99)
        #expect(Self.light(front) > Self.light(back) * 1.08 && Self.light(front) < Self.light(back) * 1.5)
    }

    @Test func aLowSunShinesThroughTheSnowAgainstTheLight() {
        let e = Self.environment(15.5), before = Self.linear(Self.baked(Self.snow, e, sun: e.sunDirection.y))
        let gains = Self.field.map { spot -> V in
            let with = Self.values(e, turn: 1, at: spot)
            var without = with
            // (The same place, seen from the other side.)
            for (eye, world) in [("ex", "x"), ("ez", "z")] { without[eye] = with[world]! * 2 - with[eye]! }
            return Self.shown(before, with) - Self.shown(before, without)
        }
        let most = gains.max { $0.x < $1.x }!
        #expect(gains.allSatisfy { $0.x > 0 } && most.x > before.x * 0.1 && most.x > most.z * 2)
    }

    @Test func onlySnowChanges() {
        for season in LiveSeasonSetting.allCases where season != .auto {
            for hour in [9.0, 12, 15.5] {
                let e = Self.environment(hour, season)
                for (name, albedo, bare) in [("rock", rgb(128, 120, 112), Float(0.9)), ("scree between", rgb(150, 142, 132), 0), ("meadow", rgb(102, 160, 62), 1), ("winter meadow", rgb(150, 138, 110), 0),
                                             ("lake", rgb(74, 130, 174), 0), ("forest", rgb(44, 82, 42), 1)] {
                    for sun in [Float(0), 0.3, 0.7, 1] {
                        let before = Self.linear(Self.baked(albedo, e, sun: sun)), after = Self.shown(before, Self.values(e, altitude: 3400, at: Self.field[40], bare: bare))
                        #expect(simd_length(after - before) < 0.025 * max(simd_length(before), 0.05), "\(season) \(hour) \(name) \(sun): \(before) \(after)")
                    }
                }
            }
        }
    }

    @Test func nothingChangesWithoutSunLowDownFarAwayOrUntold() {
        let noon = Self.environment(12), white = Self.linear(Self.baked(Self.snow, noon, sun: 0))
        var untold = Self.values(noon)
        untold["\(Self.root).inputs:finishSnowFrom"] = V(repeating: SnowGlow.never)
        for (name, values) in [("overcast", Self.values(Self.environment(12, .winter, .overcast))), ("snowfall", Self.values(Self.environment(12, .winter, .snowfall))),
                               ("night", Self.values(Self.environment(23))), ("valley", Self.values(noon, altitude: 200)), ("far", Self.values(noon, away: 1600)), ("untold", untold)] {
            #expect(simd_length(Self.shown(white, values) - white) < 1e-4, "\(name)")
        }
    }

    @Test func withoutTheSunItIsLeftOut() {
        #expect(SnowGlow.shows(Self.environment(12)) && SnowGlow.shows(Self.environment(15)) && SnowGlow.shows(Self.environment(12, .winter, .partlyCloudy)))
        for e in [Self.environment(12, .winter, .overcast), Self.environment(12, .winter, .snowfall), Self.environment(12, .winter, .foggy), Self.environment(23)] { #expect(!SnowGlow.shows(e)) }
    }

    @Test func onTheRoadOnlySnowTakesPart() {
        let e = Self.environment(15.5), light = SunLight.linear(SunLight.unlitFactor(elevation: e.sunElevation))
        func change(_ c: V) -> Float {
            let before = Self.linear(c) * light
            return Self.field.prefix(100).map { simd_length(Self.shown(before, Self.values(e, at: $0, roadLight: light), kind: .road) - before) / simd_length(before) }.max()!
        }
        #expect(change(rgb(226, 232, 240)) > 0.05)
        #expect(change(rgb(232, 232, 226)) < 0.005 && change(rgb(64, 66, 70)) < 0.005 && change(rgb(178, 158, 128)) < 0.005)
    }

    @Test func withShadowsSunAndGlowAddUpAndTheGlowIsBlue() {
        let e = Self.environment(12), white = Self.linear(Self.baked(Self.snow, e, sun: e.sunDirection.y))
        for (colour, isSnow) in [(white, true), (Self.linear(rgb(102, 160, 62)), false)] {
            var b = ReflectionGraph.Builder(root: Self.root), values = Self.values(e)
            values["colour"] = colour
            let split = SnowGlow.split(&b, "colour", before: "colour", glow: "glow", at: Self.place(.ground))
            var calculator = NodeCalculator(b, values: values)
            let sun = calculator.value(split.sun), glow = calculator.value(split.glow)
            #expect(simd_length(sun * 0.4 + glow - colour) < 1e-3)
            #expect(isSnow ? glow.z / glow.x > colour.z / colour.x * 1.15 : simd_length(glow - colour * 0.6) < 1e-3)
        }
    }

    /// Snow and shine on one surface: together as bright as before in the sun, and nothing of the shine in a shadow, where only the glow is left.
    @Test func withShadowsTheShineLiesInTheSunOnly() {
        typealias B = ReflectionGraph.Builder
        let e = Self.environment(12), white = Self.linear(Self.baked(Self.snow, e, sun: e.sunDirection.y)), shine = V(0.3, 0.25, 0.2)
        let snowy = { (b: inout B, plain: String) in SnowGlow.split(&b, plain, before: "before", glow: "glow", at: Self.place(.ground)) }
        for (colour, snow) in [(white, snowy), (Self.linear(rgb(70, 70, 74)), nil)] as [(V, ((inout B, String) -> (sun: String, glow: String))?)] {
            func parts(_ shine: V?) -> (sun: V, glow: V) {
                var b = B(root: Self.root), values = Self.values(e)
                (values["colour"], values["before"], values["shine"]) = (colour + (shine ?? .zero), colour, shine)
                if shine != nil { b.shine = "shine" }
                let split = SurfaceLight.split(&b, "colour", glow: "glow", snow: snow)
                var calculator = NodeCalculator(b, values: values)
                return (calculator.value(split.base), calculator.value(split.glow))
            }
            let with = parts(shine), without = parts(nil)
            #expect(simd_length(with.sun * 0.4 + with.glow - colour - shine) < 2e-3)
            #expect(simd_length(with.glow - without.glow) < 1e-3)
        }
    }

    /// Ground with soft shadows: what a mountain has taken of the sun cannot be taken again, and no snow turns blue twice.
    @Test func softShadowsTakeOnlyTheSunThatIsThere() {
        typealias B = ReflectionGraph.Builder
        let e = Self.environment(12), colour = Self.linear(Self.baked(Self.snow, e, sun: e.sunDirection.y))
        for snowy in [false, true] {
            for sunny in [Float(0), 0.3, 1] {
                var b = B(root: Self.root), values = Self.values(e)
                (values["colour"], values["before"], values["sunny"], values["left"]) = (colour, colour, V(repeating: sunny), V(repeating: 1 - 0.4 * sunny))
                let snow = { (b: inout B, plain: String) in SnowGlow.split(&b, plain, before: "before", glow: "left", sunny: "sunny", at: Self.place(.ground)) }
                let split = SurfaceLight.split(&b, "colour", glow: "left", snow: snowy ? snow : nil)
                var calculator = NodeCalculator(b, values: values)
                let sun = calculator.value(split.base) * sunny, glow = calculator.value(split.glow)
                // (0.4 of the light comes from the lamp, as `values` says.)
                #expect(simd_length(sun * 0.4 + glow - colour) < 2e-3)
                if sunny == 0 { #expect(simd_length(glow - colour) < 1e-3) } else { #expect(glow.x < colour.x) }
            }
        }
    }

    @Test func theGraphsAreWhole() {
        for lit in [false, true] {
            #expect(GraphText(GroundGraph.usda(lit: lit, finish: .snowGlow), material: GroundGraph.materialPath).isWhole && GraphText(RoadGraph.usda(lit: lit, finish: .snowGlow), material: RoadGraph.materialPath).isWhole)
        }
        let all: SurfaceFinish = [.noise, .relief, .roughness, .snowGlow]
        #expect(GraphText(GroundGraph.usda(lit: true, finish: all, soft: true), material: GroundGraph.materialPath).isWhole)
        #expect(GraphText(RoadGraph.usda(lit: true, finish: all, mirrors: true, soft: true), material: RoadGraph.materialPath).isWhole)
        #expect(GraphText(RoadGraph.usda(lit: true, ragged: true, finish: all, soft: true), material: RoadGraph.materialPath).isWhole)
        #expect(!GroundGraph.usda(lit: true, finish: .noise).contains("finishSnowFrom>"))
    }
}
