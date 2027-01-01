// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Metal
import QuartzCore
import RealityKit
import Synchronization
import UIKit
import simd
import ErgoLabKit

/// Draws the picture of the land in the mirror of a lake (`WaterMirror`): a second, small scene with a camera of its own. An entity can be in one scene only,
/// so this one has light copies that share the meshes and the materials of the real things. They are made a few in a frame, and only while a lake is in sight.
/// All of the copies stand in the world behind a portal that lies on the water: its plane cuts off what is below.
@MainActor
final class MirrorRender {
    /// What the scene gives every frame.
    struct Stage {
        var camera: Entity, fieldOfView: Float
        var lakes: () -> [LakeBoats.Lake]
        /// Whose children are mirrored, and what of it is not (the water itself, the grass at the wheels).
        var ground: Entity, scenery: Entity, left: () -> Set<ObjectIdentifier>
        /// The domes of the sky with the materials that show their pictures.
        var skies: [(dome: ModelEntity, material: any Material)]
        var sun: DirectionalLight?
        /// The light of the sky for lit surfaces (`SkyLightMap`).
        var skyLight: Entity?
        /// The surfaces that show the picture.
        var water: [ModelEntity]
    }

    /// Side of the picture as a share of the screen, how many copies are looked after in a frame, how far things (not the ground) are mirrored (m).
    private static let share = 0.3, visits = 10, reach: Float = 700
    /// More than the screen shows, for the ripples at its edge and for turns until the next picture.
    private static let wider: Float = 1.15

    private struct Copy { let source: ModelEntity, entity: ModelEntity, isSmall: Bool; var isWanted = true }
    private struct Target: @unchecked Sendable { let texture: any MTLTexture, resource: TextureResource }
    private struct Shown { var target: Int, view: WaterMirror.View }

    private let renderer: RealityRenderer, world = Entity(), window: ModelEntity, camera = Entity(), sun = DirectionalLight(), skyLight = Entity()
    private let device: any MTLDevice, clock = GraphicsClock()
    private var domes: [ModelEntity] = []
    private var copies: [ObjectIdentifier: Copy] = [:], round: [ModelEntity] = [], found: Set<ObjectIdentifier> = []
    private var targets: [Target] = [], targetSize = SIMD2(0, 0), isMakingTargets = false
    private var next = 0, isDrawing = false, wait = 0.0, search = 0.0, looksWithout = 0, lake: LakeBoats.Lake?, shown: Shown?, serial = 0
    private var lastCamera = matrix_identity_float4x4
    private(set) var problem: String?
    /// How often it draws: as the ride needs it, always as if it moved, or not at all (for a measurement).
    enum Pace { case normal, riding, held }
    var pace = Pace.normal
    var seesLake: Bool { lake != nil }
    /// Pictures so far and the time of the main thread for them.
    private(set) var total = (pictures: 0, milliseconds: 0.0)
    /// Is told how long the main thread has worked on a picture (ms).
    var onWork: ((Double) -> Void)?
    private var time = (sum: 0.0, longest: 0.0, frames: 0, pictures: 0), drawTime = (sum: 0.0, longest: 0.0), renderTime = 0.0, timeText = ""

    /// (Not inside the update of a frame: RealityKit refuses that.)
    init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw Failure.noDevice }
        self.device = device
        renderer = try RealityRenderer()
        renderer.cameraSettings.isToneMappingEnabled = false          // (the water does that with the rest of the scene)
        renderer.cameraSettings.antialiasing = .multisample4X
        var plane = MeshDescriptor(name: "mirror")
        let far: Float = 30_000
        plane.positions = .init([[-far, 0, -far], [far, 0, -far], [far, 0, far], [-far, 0, far]])
        plane.normals = .init([SIMD3<Float>](repeating: [0, -1, 0], count: 4))
        plane.primitives = .triangles([0, 1, 2, 0, 2, 3])          // (seen from below)
        window = ModelEntity(mesh: try MeshResource.generate(from: [plane]), materials: [PortalMaterial()])
        world.components.set(WorldComponent())
        window.components.set(PortalComponent(target: world, clippingMode: .plane(.negativeY), crossingMode: .disabled))
        renderer.entities.append(contentsOf: [world, window, camera])
        renderer.activeCamera = camera
        world.addChild(sun)
        world.addChild(skyLight)
        sun.isEnabled = false
    }

    private enum Failure: Error { case noDevice }

    /// Takes everything away: the scene is built again.
    func clear() {
        for copy in copies.values { copy.entity.removeFromParent() }
        copies = [:]
        round = []
        found = []
        lake = nil
        shown = nil
        search = 0
        serial += 1
    }

    /// One line for the report.
    var report: String {
        if let problem { return problem }
        guard let lake else { return "sky, no lake in sight" }
        return "sky and land at \(Int(lake.level)) m, \(copies.count) things, \(targetSize.x) x \(targetSize.y), \(timeText)"
    }

    // MARK: Every frame

    func step(_ stage: Stage, dt: Double) {
        guard problem == nil else { return }
        let began = CACurrentMediaTime()
        defer {
            let ms = (CACurrentMediaTime() - began) * 1000
            time = (time.sum + ms, max(time.longest, ms), time.frames + 1, time.pictures)
            if time.frames >= 120 {
                timeText = String(format: "main thread: copies %.2f ms a frame, longest %.1f, drawing %.2f ms a picture (%.2f of it RealityKit), longest %.1f; %d pictures in 120 frames, each at most %.1f ms on the graphics chip",
                                  time.sum / 120, time.longest, drawTime.sum / Double(max(time.pictures, 1)), renderTime / Double(max(time.pictures, 1)), drawTime.longest, time.pictures, clock.mean)
                (time, drawTime, renderTime) = ((0, 0, 0, 0), (0, 0), 0)
            }
        }
        let place = stage.camera.transformMatrix(relativeTo: nil), size = Self.screen()
        search -= dt
        if search <= 0, size.x > 0 {
            search = 0.4
            look(for: stage, from: place, aspect: Float(size.x / size.y))
        }
        guard let lake, let view = WaterMirror.View(camera: place, level: Float(lake.level), fieldOfView: stage.fieldOfView, aspect: Float(size.x / size.y), wider: Self.wider) else {
            if shown != nil { shown = nil; for water in stage.water { put(on: water) } }
            return
        }
        visit(stage, eye: view.eye, level: view.level)
        makeTargets(size)
        // A picture for every fourth frame is enough while the ride moves, because the shader knows from where it was taken, and fewer while it stands: drawing one
        // costs some milliseconds of the main thread.
        wait -= dt
        guard pace != .held, !isDrawing, wait <= 0, targets.count == 3, !copies.isEmpty else { return }
        let isMoving = pace == .riding || simd_distance(place.columns.3, lastCamera.columns.3) > 0.005 || simd_distance(place.columns.2, lastCamera.columns.2) > 0.0005
        wait = isMoving ? 1.0 / 16 : 0.12
        lastCamera = place
        isDrawing = true
        let serial = serial
        // (RealityKit does not let another renderer work inside its own update of a frame: right after it.)
        Task {
            guard serial == self.serial, targets.count == 3 else { return isDrawing = false }
            let began = CACurrentMediaTime()
            draw(view, stage)
            let ms = (CACurrentMediaTime() - began) * 1000
            drawTime = (drawTime.sum + ms, max(drawTime.longest, ms))
            total = (total.pictures + 1, total.milliseconds + ms)
            onWork?(ms)
        }
    }

    private static func screen() -> SIMD2<Double> {
        guard let scene = UIApplication.shared.connectedScenes.lazy.compactMap({ $0 as? UIWindowScene }).first else { return .zero }
        let size = scene.effectiveGeometry.coordinateSpace.bounds.size, scale = scene.traitCollection.displayScale
        return SIMD2(size.width, size.height) * Double(scale)
    }

    /// Which lake is in sight, and which things there are.
    private func look(for stage: Stage, from place: simd_float4x4, aspect: Float) {
        let eye = place.columns.3, back = place.columns.2, tangent = Double(tan(stage.fieldOfView * .pi / 360))
        lake = WaterMirror.lake(stage.lakes(), eye: SIMD2(Double(eye.x), Double(-eye.z)), height: Double(eye.y), towards: SIMD2(Double(-back.x), Double(back.z)),
                                halfAngle: atan(tangent * Double(aspect)) + 0.1)
        looksWithout = lake == nil ? looksWithout + 1 : 0
        // (Some seconds without a lake: the copies would keep meshes that the scene has long given back.)
        if looksWithout > 15, !copies.isEmpty { clear() }
        guard lake != nil, round.isEmpty else { return }
        // The copies of what was not met in the last round are of things that are gone.
        for (key, copy) in copies where !found.contains(key) {
            copy.entity.removeFromParent()
            copies[key] = nil
        }
        found = []
        let left = stage.left()
        func collect(_ entity: Entity) {
            guard !left.contains(ObjectIdentifier(entity)) else { return }
            if let model = entity as? ModelEntity, model.model != nil { round.append(model) }
            for child in entity.children { collect(child) }
        }
        for root in [stage.scenery, stage.ground] { for child in root.children { collect(child) } }          // (from the end: the ground first)
    }

    /// Looks after some of the things: makes a copy, gives it the mesh and the material of now, or takes it out of sight.
    private func visit(_ stage: Stage, eye: SIMD3<Float>, level: Float) {
        for _ in 0..<min(Self.visits, round.count) {
            let source = round.removeLast(), key = ObjectIdentifier(source)
            guard source.scene != nil, let model = source.model else { continue }
            found.insert(key)
            let bounds = model.mesh.bounds, place = source.transformMatrix(relativeTo: nil), middle = place * SIMD4(bounds.center, 1)
            let half = simd_length(bounds.extents) / 2, isGround = source.parent === stage.ground
            let away = max(simd_distance(SIMD3(middle.x, middle.y, middle.z), eye) - half, 0)
            let isWanted = source.isEnabledInHierarchy && (isGround || away < Self.reach) && WaterMirror.shows(top: middle.y + bounds.extents.y / 2, level: level, reach: half, away: away)
            if var copy = copies[key] {
                copy.isWanted = isWanted
                copies[key] = copy
                copy.entity.isEnabled = isWanted
                guard isWanted else { continue }
                copy.entity.model = model
                takeLight(copy.entity, like: source, stage)
                copy.entity.setTransformMatrix(place, relativeTo: nil)
            } else if isWanted {
                let entity = ModelEntity(mesh: model.mesh, materials: model.materials)
                entity.setTransformMatrix(place, relativeTo: nil)
                takeLight(entity, like: source, stage)
                world.addChild(entity)
                copies[key] = Copy(source: source, entity: entity, isSmall: half < 15)
            }
        }
    }

    /// Things that the light of the sky shines on get it here too, from the lamp of this scene.
    private func takeLight(_ copy: ModelEntity, like source: ModelEntity, _ stage: Stage) {
        let receiver = source.components[ImageBasedLightReceiverComponent.self]
        if let light = stage.skyLight, receiver?.imageBasedLight === light {
            if !copy.components.has(ImageBasedLightReceiverComponent.self) { copy.components.set(ImageBasedLightReceiverComponent(imageBasedLight: skyLight)) }
        } else { copy.components.remove(ImageBasedLightReceiverComponent.self) }
    }

    // MARK: The picture

    private func makeTargets(_ screen: SIMD2<Double>) {
        let size = SIMD2(Int(screen.x * Self.share), Int(screen.y * Self.share))
        guard size != targetSize, size.x > 8, size.y > 8, !isMakingTargets, !isDrawing else { return }
        isMakingTargets = true
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: size.x, height: size.y, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .private
        Task {
            do {
                var made: [Target] = []
                for _ in 0..<3 {
                    guard let texture = device.makeTexture(descriptor: descriptor) else { throw Failure.noDevice }
                    made.append(Target(texture: texture, resource: try await TextureResource(from: LowLevelTexture(deviceResource: LowLevelDeviceResource(texture: texture)))))
                }
                (targets, targetSize, shown) = (made, size, nil)
            } catch { problem = "land: \(error)" }
            isMakingTargets = false
        }
    }

    private func draw(_ view: WaterMirror.View, _ stage: Stage) {
        // What moves goes to where it is now; the domes of the sky go with the eye.
        for copy in copies.values where copy.isSmall && copy.isWanted { copy.entity.setTransformMatrix(copy.source.transformMatrix(relativeTo: nil), relativeTo: nil) }
        while domes.count < stage.skies.count {
            let dome = ModelEntity()
            // (In this order: the clouds are drawn over the sky.)
            dome.components.set(ModelSortGroupComponent(group: Self.skyOrder, order: Int32(domes.count)))
            world.addChild(dome)
            domes.append(dome)
        }
        for (n, dome) in domes.enumerated() {
            dome.isEnabled = n < stage.skies.count
            guard n < stage.skies.count, let mesh = stage.skies[n].dome.model?.mesh else { continue }
            dome.model = ModelComponent(mesh: mesh, materials: [stage.skies[n].material])
            dome.setTransformMatrix(stage.skies[n].dome.transformMatrix(relativeTo: nil), relativeTo: nil)
        }
        sun.isEnabled = stage.sun != nil
        if let real = stage.sun {
            sun.light = real.light
            sun.orientation = real.orientation(relativeTo: nil)
        }
        if let light = stage.skyLight?.components[ImageBasedLightComponent.self] { skyLight.components.set(light) }
        window.position = SIMD3(view.eye.x, view.level - WaterMirror.margin, view.eye.z)
        camera.components.set(ProjectiveTransformCameraComponent(projectionMatrix: view.projection(near: 0.3)))
        camera.setTransformMatrix(view.transform, relativeTo: nil)
        let target = next, serial = serial, water = stage.water
        do {
            let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: targets[target].texture))
            let began = CACurrentMediaTime()
            defer { renderTime += (CACurrentMediaTime() - began) * 1000 }
            try renderer.updateAndRender(deltaTime: 1.0 / 15, cameraOutput: output, whenScheduled: { [clock] _ in clock.start() }, onComplete: { [weak self, clock] _ in
                clock.stop()
                Task { @MainActor in self?.finish(target, view, serial, water) }
            })
            next = (next + 1) % 3
            time.pictures += 1
        } catch {
            isDrawing = false
            problem = "land: \(error)"
        }
    }

    private static let skyOrder = ModelSortGroup(depthPass: nil)

    /// The picture is there: the water shows it from now on, together with the camera it was made with.
    private func finish(_ target: Int, _ view: WaterMirror.View, _ serial: Int, _ water: [ModelEntity]) {
        isDrawing = false
        guard serial == self.serial, lake != nil else { return }
        shown = Shown(target: target, view: view)
        for one in water { put(on: one) }
    }

    private func put(on water: ModelEntity) {
        guard var material = water.model?.materials.first as? ShaderGraphMaterial else { return }
        put(on: &material)
        water.model?.materials = [material]
    }

    /// Gives the material of the water the newest picture (or none).
    func put(on material: inout ShaderGraphMaterial) {
        func set(_ input: ReflectionGraph.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
        do {
            guard let shown, shown.target < targets.count else { return try set(.landShare, .float(0)) }
            let rows = shown.view.rows
            try set(.land, .textureResource(targets[shown.target].resource))
            try set(.landLevel, .float(shown.view.level))
            try set(.landEye, .simd3Float(shown.view.eye))
            try set(.landX, .simd3Float(rows.x))
            try set(.landY, .simd3Float(rows.y))
            try set(.landW, .simd3Float(rows.w))
            try set(.landShare, .float(1))
        } catch { problem = "land: \(error)" }
    }
}

/// How long the graphics chip has worked on the pictures of a renderer of its own: from the moment when its work was handed over until it was done. (With other
/// work between it is too much. Signals of Metal before and after would be more exact, but the simulator crashed while they were in use.)
private final class GraphicsClock: Sendable {
    private let times = Mutex((start: 0.0, mean: 0.0))

    /// Milliseconds of a picture, a running mean.
    var mean: Double { times.withLock { $0.mean } }

    func start() { times.withLock { $0.start = CACurrentMediaTime() } }
    func stop() {
        times.withLock { let ms = (CACurrentMediaTime() - $0.start) * 1000; $0.mean = $0.mean == 0 ? ms : $0.mean * 0.95 + ms * 0.05 }
    }
}
