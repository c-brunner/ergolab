// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import Metal
import simd
import UIKit
import ErgoLabKit

// Part of `PlaygroundScene`: the figure, the camera, dust and breath.
extension PlaygroundScene {
    func updateRiderModel() {
        guard let materials = figureMaterials else { return }
        let running = model.sport == .running
        appliedSport = model.sport
        guard let first = (running ? runnerVariants : riderVariants).first else { return }
        rider.model = ModelComponent(mesh: first, materials: materials)
        riderFrame = 0
        cockpitFrame = -1
        frontWheel.isEnabled = !running
        rearWheel.isEnabled = !running
        if let wheelMesh {
            frontWheel.model = ModelComponent(mesh: wheelMesh, materials: materials)
            rearWheel.model = ModelComponent(mesh: wheelMesh, materials: materials)
        }
    }

    /// The breath in the cold, at the mouth of the figure. (Not seen from the saddle: there it would lie in front of the eyes.)
    func updateBreath(dt: Double, moving: Bool, snowLine: Double, season: LiveSeason) {
        breath.advance(dt)
        guard model.settings.coldBreath, model.cameraMode.showsRider, tunnelDark < 0.5,
              ColdBreath.isCold(season: season, altitude: lastGround, snowLine: snowLine, precipitation: precipitationKind) else { return }
        breathPhase += dt * ColdBreath.rate(moving: moving)
        breathWait -= dt
        let strength = ColdBreath.strength(phase: breathPhase)
        guard strength > 0.1, breathWait <= 0 else { return }
        breathWait = 0.07
        breath.breathe(at: rider.position + rider.orientation.act(ColdBreath.mouth(model.sport)), forward: rider.orientation.act(SIMD3(0, 0, -1)), speed: moving ? model.speedKmh / 3.6 : 0, strength: strength)
    }

    func clearConfetti() {
        confetti = nil
        for entity in confettiEntities { entity.removeFromParent() }
        confettiEntities = []
    }

    /// Fires the confetti when the rider reaches the finish, and moves the pieces.
    func updateConfetti(from before: Double, dt: Double) {
        guard let route, let environment else { return }
        let shot = route.totalMeters - FinishConfetti.trigger
        if model.isPlaying, before < shot, distance >= shot, tunnelDark < 0.5 {
            clearConfetti()
            let end = route.totalMeters, place = route.point(at: end), tangent = route.tangent(at: end - 1)
            let keptGround = lastGround
            let height = roadHeight(east: place.x, north: place.y, at: end)
            lastGround = keptGround          // (the rider is not there yet)
            let pieces = FinishConfetti(centre: SIMD3(Float(place.x), Float(height), Float(-place.y)), along: SIMD2(Float(tangent.x), Float(-tangent.y)),
                                        halfRoad: Float(surfaces.width(at: end) / 2))
            let light = SunLight.unlitFactor(elevation: environment.sunElevation), mesh = MeshResource.generatePlane(width: 1, height: 1)
            let materials = FinishConfetti.colours.map { colour in
                var material = UnlitMaterial(color: UIColor(red: CGFloat(colour.x * light), green: CGFloat(colour.y * light), blue: CGFloat(colour.z * light), alpha: 1))
                material.faceCulling = .none
                return material
            }
            confettiEntities = pieces.pieces.map { piece in
                let entity = ModelEntity(mesh: mesh, materials: [materials[piece.colour]])
                entity.scale = SIMD3(piece.size.x, piece.size.y, 1)
                entity.isEnabled = false
                root.addChild(entity)
                return entity
            }
            confetti = (pieces, 0)
        }
        guard var current = confetti else { return }
        current.time += dt
        confetti = current
        guard current.time < FinishConfetti.duration else { clearConfetti(); return }
        for (index, entity) in confettiEntities.enumerated() {
            guard let pose = current.pieces.pose(index, at: current.time) else { continue }
            entity.position = pose.position
            entity.orientation = pose.orientation
            entity.isEnabled = true
        }
    }

    /// Every puff has an entity of its own, made when it is first needed and hidden when the puff is gone.
    func drawPuffs() {
        let all = puffs.puffs + breath.puffs + carSpray.puffs + slideSnow.puffs
        while puffEntities.count < all.count {
            let entity = ModelEntity(mesh: .generatePlane(width: 1, height: 1))
            entity.isEnabled = false
            root.addChild(entity)
            puffEntities.append(entity)
        }
        let towardsCamera = camera.orientation(relativeTo: root)
        for (index, entity) in puffEntities.enumerated() {
            guard index < all.count, all[index].isAlive, let material = puffMaterial(all[index]) else {
                if entity.isEnabled { entity.isEnabled = false }
                continue
            }
            let puff = all[index]
            entity.model?.materials = [material]
            entity.position = puff.position
            entity.orientation = towardsCamera
            entity.scale = SIMD3(repeating: puff.size)
            entity.isEnabled = true
        }
    }

    /// One of `puffSteps` materials of rising opacity, in the light of the time of day.
    func puffMaterial(_ puff: GroundPuffs.Puff) -> UnlitMaterial? {
        let steps = Self.puffSteps, step = min(Int((puff.opacity / Self.puffStrongest * Float(steps)).rounded()), steps)
        guard step > 0 else { return nil }
        if let made = puffMaterials[puff.kind]?.steps[step] { return made }
        if puffMaterials[puff.kind] == nil {
            if puffTexture == nil { puffTexture = try? makeTexture(rgba: GroundPuffs.texture(), width: 64, height: 64, mipmaps: true, alpha: true) }
            guard let puffTexture, let environment else { return nil }
            let c = puff.kind.colour * SunLight.unlitFactor(elevation: environment.sunElevation)
            var base = UnlitMaterial()
            base.color = .init(tint: UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1), texture: .init(puffTexture))
            base.writesDepth = false          // (The picture effects would shade the whole square.)
            puffMaterials[puff.kind] = (base, [:])
        }
        guard var material = puffMaterials[puff.kind]?.base else { return nil }
        material.blending = .transparent(opacity: .init(floatLiteral: Float(step) / Float(steps) * Self.puffStrongest))
        puffMaterials[puff.kind]?.steps[step] = material
        return material
    }
    private static let puffSteps = 16
    private static let puffStrongest: Float = 0.7

    /// The first-person view shows the handlebar with the hands (cycling) or the swinging arms (running) on the camera itself.
    private func updateCockpit(mode: CameraMode, sport: LiveSport) {
        let visible = !mode.showsRider && objectMaterial != nil
        cockpit.isEnabled = visible
        camera.camera.near = visible ? 0.1 : 0.3
        guard visible, let materials = figureMaterials else { return }
        let meshes = sport == .running ? cockpitRunningMeshes : cockpitMeshes
        guard !meshes.isEmpty else { return }
        let frame = sport == .running ? RiderMotion.frameIndex(phase: crankPhase, frames: meshes.count) : 0
        if frame != cockpitFrame || cockpit.model == nil {
            cockpit.model = ModelComponent(mesh: meshes[min(frame, meshes.count - 1)], materials: materials)
            cockpitFrame = frame
        }
        // Cycling: the bike rocks gently with the pedal strokes.
        if sport == .cycling {
            let sway = Float(sin(crankPhase * 2 * .pi)) * 0.006
            cockpit.position = SIMD3(sway, 0, 0)
            cockpit.orientation = simd_quatf(angle: sway * 0.8, axis: [0, 0, 1])
        } else {
            cockpit.position = .zero
            cockpit.orientation = simd_quatf(angle: 0, axis: [0, 1, 0])
        }
    }

    func updateCamera(route: LocalRoute, dt: Double) {
        let mode = model.cameraMode
        let sport = model.sport
        let lift = surfaces.lift(at: distance), cameraLift = surfaces.lift(at: distance - model.cameraMode.behindDistance(for: sport))
        let pose = ChaseCamera.pose(route: route, distance: distance, behind: mode.behindDistance(for: sport), lookAhead: mode.lookAhead) { [surfaces] in surfaces.ridingOffset(at: $0) }
        let blend = FollowSmoothing.factor(dt: dt, tau: 0.35)
        let ahead = smoothedTarget.map { $0 + (pose.target - $0) * blend } ?? pose.target
        smoothedTarget = ahead
        let target = mode.showsRider ? ChaseCamera.keepingInView(rider: pose.rider, from: pose.position, target: ahead) : ahead

        updateRoadLevels(route: route)
        // The road does not follow the ground over a bridge or through a tunnel: the camera and the rider stand on the road.
        let back = distance - mode.behindDistance(for: sport)
        let cameraGround = back >= 0 ? laneHeight(route: route, at: back) : roadHeight(east: pose.position.x, north: pose.position.y, at: back)
        let targetGround = roadHeight(east: target.x, north: target.y, at: distance + mode.lookAhead)
        let position = SIMD3<Float>(Float(pose.position.x), Float(cameraGround + cameraLift + mode.cameraHeight(for: sport)), Float(-pose.position.y))
        let looking = SIMD3<Float>(Float(target.x), Float(targetGround + lift + mode.lookAtHeight(for: sport)), Float(-target.y))
        camera.look(at: looking, from: position, relativeTo: nil)
        sky.position = position
        cloudSky.position = position
        updateCockpit(mode: mode, sport: sport)

        // The figure: on the road, tilted with the slope, leaning into bends, legs and wheels turning.
        let heading = pose.heading
        let behindHeight = laneHeight(route: route, at: distance - 1), aheadHeight = laneHeight(route: route, at: distance + 1)
        let riderGround = laneHeight(route: route, at: distance)
        var turnRate = 0.0
        if let lastHeading, dt > 0 { turnRate = RiderMotion.angleDifference(from: lastHeading, to: heading) / dt }
        lastHeading = heading
        let moving = model.isPlaying && !waitingNow
        let smoothing = FollowSmoothing.factor(dt: dt, tau: 0.3)
        smoothedPitch += (RiderMotion.pitch(heightBehind: behindHeight, heightAhead: aheadHeight, span: 2) - smoothedPitch) * smoothing
        smoothedLean += (RiderMotion.lean(speed: moving ? model.speedKmh / 3.6 : 0, turnRate: turnRate) - smoothedLean) * smoothing

        rider.isEnabled = mode.showsRider
        rider.position = SIMD3<Float>(Float(pose.rider.x), Float(riderGround + lift), Float(-pose.rider.y))
        rider.orientation = simd_quatf(angle: Float(-heading), axis: [0, 1, 0])
            * simd_quatf(angle: Float(smoothedPitch), axis: [1, 0, 0])
            * simd_quatf(angle: Float(-smoothedLean), axis: [0, 0, 1])
        let variants = sport == .running ? runnerVariants : riderVariants
        let frameIndex = RiderMotion.frameIndex(phase: crankPhase, frames: variants.count)
        if frameIndex != riderFrame, frameIndex < variants.count, var component = rider.model {
            component.mesh = variants[frameIndex]
            rider.model = component
            riderFrame = frameIndex
        }
        let spin = simd_quatf(angle: -Float(wheelAngle.truncatingRemainder(dividingBy: 2 * .pi)), axis: [1, 0, 0])
        frontWheel.orientation = spin
        rearWheel.orientation = spin
        updateBikeLight(route: route, sport: sport)
        if let environment { sun.look(at: rider.position, from: rider.position + environment.sunDirection * 100, relativeTo: nil) }
    }
}
