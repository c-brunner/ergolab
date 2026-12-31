// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import UIKit
import simd
import ErgoLabKit

/// Splashes, debris and other small things that fly (`RenderFeature.particles`): emitters of RealityKit (`ParticleEmitterComponent`, simulated on the graphics chip) with
/// the numbers of `RideParticles`. They fly together with the soft puffs (`GroundPuffs`), only those of mud are not drawn then.
@MainActor
final class ParticleGroup: SceneGroup {
    private struct Emitter {
        var entity: Entity, look: RideParticles.Look, share: Float, isOn: Bool
    }
    private let stage: SceneStage
    /// One for each kind, made when it is first needed.
    private var emitters: [RideParticles.Kind: Emitter] = [:], pictures: [RideParticles.Picture: TextureResource] = [:], hasAsked = false
    private var lastPhase: Double?, shoeLeft = 0.0, splashLeft = 0.0, frontLeft = 0.0, shoe = SIMD3<Float>.zero
    private var falls: [RideParticles.Fall] = [], fallsFrom: Double?, fallTiles = -1, fallWait = 0.0, fallSerial = 0, isLooking = false
    private var written = 0
    init(stage: SceneStage) { self.stage = stage }

    private var isOn: Bool { stage.settings.render.contains(.particles) }

    /// What an emitter should do now.
    private struct Wish { var look: RideParticles.Look, place: SIMD3<Float>, way: SIMD3<Float> }

    func step(_ dt: Double) {
        guard isOn, let environment = stage.environment else { return }
        makePictures()
        var wishes: [RideParticles.Kind: Wish] = [:]
        // (Nothing new while the ride stands; what flies lands.)
        if stage.isRiding {
            wheels(dt, into: &wishes)
            vehicles(into: &wishes)
            if environment.season != .winter { water(dt, environment, into: &wishes) }
        } else {
            lastPhase = nil
            (shoeLeft, splashLeft, frontLeft) = (0, 0, 0)
        }
        draw(wishes, light: SunLight.unlitFactor(elevation: environment.sunElevation))
    }

    func clear() {
        jumped()
        falls = []
        fallsFrom = nil
        fallSerial += 1
        isLooking = false
        fallWait = 0
    }

    /// What flies is gone with its emitter.
    func jumped() {
        for one in emitters.values { stage.remove(one.entity) }
        emitters = [:]
        lastPhase = nil
        (shoeLeft, splashLeft, frontLeft) = (0, 0, 0)
        fallsFrom = nil
    }

    // MARK: What flies

    private func wheels(_ dt: Double, into wishes: inout [RideParticles.Kind: Wish]) {
        let isRunner = stage.sport == .running, phase = stage.phase, before = lastPhase ?? phase, behind = stage.cameraBehind
        lastPhase = phase
        // (Seen from the handlebar it would fly before the face, or behind the eyes.)
        guard behind > 0 else { return }
        let surface = stage.surfaces.surface(at: stage.distance), forward = stage.forward, flat = simd_normalize(SIMD3(forward.x, 0, forward.z)), across = SIMD3(-flat.z, 0, flat.x)
        let speed = RideParticles.step(speed: stage.speedKmh / 3.6), grade = RideParticles.step(grade: Double(forward.y / max(hypot(forward.x, forward.z), 0.1)))
        let reach = RideParticles.reach(behind: behind), axle = -RiderMesh.rearAxle.z
        func thrown() -> [RideParticles.Kind: RideParticles.Look] {
            RideParticles.thrown(stage.thrown, surface: surface, precipitation: stage.precipitation, inTunnel: stage.tunnelDark > 0.5, speed: speed, grade: grade, isShoe: isRunner, reach: reach)
        }
        if isRunner {
            shoeLeft -= dt
            splashLeft -= dt
            if let landing = Footfall.landing(from: before, to: phase) {
                shoe = stage.rider + across * (landing.foot == .right ? 0.085 : -0.085) + forward * 0.25
                if stage.isWater(at: shoe, along: stage.distance + 0.25) { splashLeft = RideParticles.shoeTime } else { shoeLeft = RideParticles.shoeTime }
            }
            if splashLeft > 0, let look = RideParticles.splash(speed: speed, grade: grade, isShoe: true, reach: reach) { wishes[.splash] = Wish(look: look, place: shoe + SIMD3(0, 0.04, 0), way: flat) }
            if shoeLeft > 0 { for (kind, look) in thrown() { wishes[kind] = Wish(look: look, place: shoe + SIMD3(0, 0.03, 0), way: flat) } }
            return
        }
        let rear = stage.rider + forward * axle, front = stage.rider - forward * axle
        for (kind, look) in thrown() { wishes[kind] = Wish(look: look, place: rear - flat * (look.box.z / 2 + 0.06) + SIMD3(0, 0.05, 0), way: flat) }
        splashLeft = stage.isWater(at: rear, along: stage.distance + Double(axle)) ? RideParticles.splashTime : splashLeft - dt
        frontLeft = stage.isWater(at: front, along: stage.distance - Double(axle)) ? RideParticles.splashTime : frontLeft - dt
        guard splashLeft > 0 || frontLeft > 0, let look = RideParticles.splash(speed: speed, grade: grade, isShoe: false, reach: reach) else { return }
        if splashLeft > 0 { wishes[.splash] = Wish(look: look, place: rear + SIMD3(0, 0.04, 0), way: flat) }
        if frontLeft > 0 { wishes[.frontSplash] = Wish(look: look, place: front + SIMD3(0, 0.04, 0), way: flat) }
    }

    /// The nearest vehicle with a motor on a wet road.
    private func vehicles(into wishes: inout [RideParticles.Kind: Wish]) {
        guard stage.settings.carSpray, stage.tunnelDark < 0.5, stage.precipitation == .rain else { return }
        let here = stage.distance
        guard let one = stage.oncoming.filter({ $0.car.kind != .bike && $0.car.kind != .tractor && $0.car.kind != .plough && $0.car.along > here - 25 && $0.car.along < here + 130 })
            .min(by: { abs($0.car.along - here - 10) < abs($1.car.along - here - 10) }), stage.roadLevels.resolve(at: one.car.along, ground: 0).mode != .tunnel else { return }
        let half: Float = one.car.kind == .motorcycle ? 0.1 : one.car.kind.isHeavy ? 1.1 : 0.75
        let way = one.orientation.act(SIMD3(0, 0, -1)), place = one.position - way * max(Float(one.car.back) - 0.4, 0.4) + SIMD3(0, 0.18, 0)
        guard let look = RideParticles.behindVehicle(.ofCar(lies: false, precipitation: stage.precipitation), speed: RideParticles.step(speed: one.car.speed), half: half, near: simd_distance(place, stage.eye)) else { return }
        wishes[.carDrops] = Wish(look: look, place: place, way: way)
    }

    /// The two nearest places ahead where a brook falls or rushes.
    private func water(_ dt: Double, _ environment: LiveEnvironment, into wishes: inout [RideParticles.Kind: Wish]) {
        findFalls(dt)
        let eye = stage.eye, forward = stage.forward
        guard stage.tunnelDark < 0.5 else { return }
        let near = falls.lazy.map { (fall: $0, away: simd_distance($0.place, eye)) }.filter { $0.away < RideParticles.fallSeen && simd_dot($0.fall.place - eye, forward) > 0 }.sorted { $0.away < $1.away }.prefix(2)
        for (one, kind) in zip(near, [RideParticles.Kind.fallDrops, .farDrops]) {
            guard let look = RideParticles.atFall(one.fall, season: environment.season, away: one.away) else { continue }
            wishes[kind] = Wish(look: look, place: one.fall.place, way: one.fall.way)
        }
    }

    /// Looks for them every 150 m, and again when more heights have come.
    private func findFalls(_ dt: Double) {
        fallWait -= dt
        let here = stage.distance
        guard fallWait <= 0, !isLooking, let route = stage.route, let sampler = stage.sampler, fallsFrom.map({ abs($0 - here) > 150 }) ?? true || fallTiles != stage.tilesArrived else { return }
        fallWait = 2
        let end = min(here + 350, route.totalMeters)
        guard stage.hasLand(from: here, to: end) else { return }
        let ways = stage.waterways(from: here, to: end), now = stage.now, serial = fallSerial, tiles = stage.tilesArrived
        isLooking = true
        Task {
            let found = await Task.detached(priority: .utility) { RideParticles.falls(ways, route: route, from: here - 20, to: end) { sampler.nearHeight(east: $0, north: $1) } }.value
            guard serial == fallSerial else { return }
            isLooking = false
            guard now == stage.now else { return }
            (falls, fallsFrom, fallTiles) = (found, here, tiles)
        }
    }

    // MARK: Emitters

    private func draw(_ wanted: [RideParticles.Kind: Wish], light: Float) {
        let kinds = RideParticles.kept(wanted.keys), wishes = wanted.filter { kinds.contains($0.key) }
        for (kind, one) in emitters where one.isOn && wishes[kind] == nil {
            one.entity.components[ParticleEmitterComponent.self]?.isEmitting = false
            emitters[kind]?.isOn = false
        }
        guard !wishes.isEmpty else { return }
        // (In steps: a share that changes a little is not worth new numbers.)
        let share = (RideParticles.share(of: wishes.values.map(\.look)) * 10).rounded(.down) / 10
        for (kind, wish) in wishes {
            let entity = emitters[kind]?.entity ?? Entity()
            entity.position = wish.place
            entity.orientation = simd_quatf(angle: atan2(-wish.way.x, -wish.way.z), axis: [0, 1, 0])
            if let old = emitters[kind], old.isOn, old.look == wish.look, old.share == share { continue }
            // (Written again it goes on: what flies stays. Off for a moment and on again as well.)
            guard var component = entity.components[ParticleEmitterComponent.self] ?? emitter(wish.look) else { continue }
            if emitters[kind]?.look != wish.look || emitters[kind]?.share != share { set(wish.look, share: share, light: light, haze: haze(at: wish.place), on: &component) }
            component.isEmitting = true
            entity.components.set(component)
            if emitters[kind] == nil { stage.add(entity) }
            emitters[kind] = Emitter(entity: entity, look: wish.look, share: share, isOn: true)
            written += 1
        }
    }

    private func haze(at place: SIMD3<Float>) -> Float { Float(stage.haze(Double(simd_distance(place, stage.rider)))) }

    /// The pictures, once: they are worked out and handed over away from the frames. Until one is there its kind does not fly.
    private func makePictures() {
        guard !hasAsked else { return }
        hasAsked = true
        Task {
            for kind in RideParticles.Picture.allCases {
                guard let image = await Task.detached(priority: .utility, operation: { Self.image(kind) }).value else { continue }
                pictures[kind] = try? await TextureResource(image: image, withName: nil, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll))
            }
        }
    }
    private nonisolated static func image(_ kind: RideParticles.Picture) -> CGImage? {
        let size = RideParticles.pictureSize
        guard let data = CGDataProvider(data: Data(RideParticles.pixels(kind)) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private func emitter(_ look: RideParticles.Look) -> ParticleEmitterComponent? {
        guard let picture = pictures[look.picture] else { return nil }
        var component = ParticleEmitterComponent()
        component.timing = .repeating(warmUp: nil, emit: .init(duration: 36_000))
        component.emitterShape = .box
        component.birthLocation = .volume
        component.birthDirection = .local
        // What has left the wheel stays in the world.
        component.particlesInheritTransform = false
        component.mainEmitter.image = picture
        component.mainEmitter.isLightingEnabled = false
        component.mainEmitter.blendMode = .alpha
        return component
    }

    /// The numbers of the rule in the words of RealityKit. Particles are not dimmed by themselves at night: the light is in their colour. The fog takes from what they cover.
    private func set(_ look: RideParticles.Look, share: Float, light: Float, haze: Float, on component: inout ParticleEmitterComponent) {
        let speed = simd_length(look.velocity), alpha = CGFloat(look.opacity * (1 - haze))
        func colour(_ c: SIMD3<Float>) -> UIColor { UIColor(red: CGFloat(c.x * light), green: CGFloat(c.y * light), blue: CGFloat(c.z * light), alpha: alpha) }
        component.emitterShapeSize = look.box
        component.emissionDirection = speed > 0.01 ? look.velocity / speed : SIMD3(0, 1, 0)
        component.speed = speed
        component.speedVariation = look.speedSpread
        component.mainEmitter.birthRate = look.rate * share
        component.mainEmitter.lifeSpan = Double(look.life)
        component.mainEmitter.lifeSpanVariation = Double(look.lifeSpread)
        component.mainEmitter.spreadingAngle = look.cone
        component.mainEmitter.size = look.size
        component.mainEmitter.sizeVariation = look.sizeSpread
        component.mainEmitter.sizeMultiplierAtEndOfLifespan = 1
        component.mainEmitter.acceleration = SIMD3(0, -look.gravity, 0)
        component.mainEmitter.angleVariation = .pi
        component.mainEmitter.angularSpeedVariation = look.turns
        component.mainEmitter.color = .constant(.random(a: colour(look.colours[0]), b: colour(look.colours[1])))
        component.mainEmitter.opacityCurve = .constant
        guard let burst = look.burst else { component.spawnedEmitter = nil; return }
        var small = component.mainEmitter
        // (As many as its rate gives in the one frame in which the drop lands.)
        small.birthRate = burst.count * 30
        small.lifeSpan = Double(burst.life)
        small.lifeSpanVariation = Double(burst.life) * 0.3
        small.size = burst.size
        small.sizeVariation = burst.size * 0.4
        small.spreadingAngle = 1.1
        component.spawnedEmitter = small
        component.spawnOccasion = .onDeath
        component.spawnVelocityFactor = 0.25
        component.spawnSpreadFactor = 1
        component.spawnInheritsParentColor = true
    }

    var report: String {
        guard isOn else { return "Particles: off" }
        let working = emitters.filter(\.value.isOn), most = working.values.reduce(0) { $0 + $1.look.most * $1.share }
        return "Particles: \(working.isEmpty ? "none now" : working.keys.map(\.rawValue).sorted().joined(separator: ", ")), at most \(Int(most)) of \(Int(RideParticles.capacity)); \(emitters.count) emitters made, written \(written) times; \(falls.count) falls and rapids near"
    }
    var sights: [SceneSight] {
        emitters.filter(\.value.isOn).map { SceneSight(name: $0.key.rawValue.lowercased(), place: $0.value.entity.position, away: 4) }
            + falls.map { SceneSight(name: "fall", place: $0.place, away: 12) }
    }
}
