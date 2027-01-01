// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation
import RealityKit
import Metal
import simd
import UIKit
import ErgoLabKit

/// The 3D scene of the Playground tab (the live view spike, see Plans/live-view-plan.md): terrain streamed along the
/// route, a road ribbon, plants and rocks, a sky, and a camera that follows a simulated rider. It does not touch the real
/// live workout. All sizes are metres, x east, y up, z south.
@MainActor
final class PlaygroundScene {
    private struct Ring {
        let zoom: Int
        /// Terrain tiles around the rider's tile (a 3 x 3 block).
        let radius: Int
        let textureStride: Int
        /// Deep enough to close the step to the next level (up to 65 m between zoom 14 and 12 and 150 m between 12 and 10 were measured).
        let skirt: Float
        let haze: Float
    }

    private static let rings: [Int: Ring] = [
        14: Ring(zoom: 14, radius: 1, textureStride: 1, skirt: 100, haze: 0.0),
        12: Ring(zoom: 12, radius: 1, textureStride: 1, skirt: 250, haze: 0.3),
        10: Ring(zoom: 10, radius: 1, textureStride: 2, skirt: 250, haze: 0.62)
    ]
    private static let maxNearTiles = 14
    private static let chunkLength = 250.0
    private static let lookBehind = 300.0
    private static let lookAhead = 1500.0

    private enum TerrainTileMesh: Sendable { case fine(MeshData), coarse(CoarseMesh) }

    private enum TileStatus { case loading, loaded, failed(Date) }

    let model: PlaygroundModel
    /// Groups of features with files of their own.
    private lazy var groups: [any SceneGroup] = { let stage = SceneStage(self); return [SkyGroup(stage: stage), AnimalGroup(stage: stage), VillageGroup(stage: stage), RoadGroup(stage: stage), LandGroup(stage: stage), ParticleGroup(stage: stage)] }()
    /// What the groups draw now, for pictures while testing.
    var sights: [SceneSight] { groups.flatMap(\.sights) }

    // Scene graph
    let root = Entity()
    let terrainRoot = Entity()
    let sceneryRoot = Entity()
    private let camera = PerspectiveCamera()
    let sun = DirectionalLight()
    private let sky = ModelEntity()
    /// The clouds: a second, slightly smaller dome with a transparent cloud texture that turns slowly (the wind).
    private let cloudSky = ModelEntity()
    /// Stars and moon between the two domes.
    private let stars = ModelEntity(), moon = ModelEntity()
    /// The light of the street lamps of each detail piece, and its material (`nil` by day).
    private var detailLamps: [Int: ModelEntity] = [:]
    /// The ring around the sun or the moon, the red lamps on masts by piece, the balls of light around lamps in fog.
    private let halo = ModelEntity()
    private var detailBeacons: [Int: Entity] = [:], beaconLook: (mesh: MeshResource, material: UnlitMaterial)?, beaconClock = 0.0, veilMaterial: ShaderGraphMaterial?, veilShare: Float = 0, veilGraph: ShaderGraphMaterial?, veilLoading = false, veilProblem: String?
    /// Shadows of the clouds: their picture (black: none), how strong they are, and the material of the far terrain that shows them.
    private var cloudShadows: TextureResource?, cloudShadeAmount: Float = 0
    private var farGraph: ShaderGraphMaterial?, farLoading = false, farProblem: String?
    /// Rainbow, aircraft with trails, balloons by piece of the way. The trails are drawn before the clouds, which cover them.
    private let rainbow = ModelEntity(), skyOrder = ModelSortGroup(depthPass: nil)
    private var aircraftLights: [(entity: Entity, flash: ModelEntity)] = []
    private var aircraft: [ModelEntity] = [], flightClock = 260.0
    /// Oncoming cars (`RoadTraffic`): the simulation, what is drawn, and what is looked up now and then: the usable stretch, roundabouts by detail piece.
    private var traffic = RoadTraffic(), carEntities: [Int: ModelEntity] = [:], carMeshes: [Int: MeshResource] = [:]
    /// The cyclists among them: frames of the legs by look, the wheels of each, the spray behind the nearest car.
    private var carBeams: [Int: (entity: ModelEntity, start: Double, tiles: Int)] = [:], carBeamMaterial: UnlitMaterial?
    private var motorcycleMeshes: [MeshResource] = [], tractorMeshes: [MeshResource] = [], trailers: [Int: ModelEntity] = [:]
    /// Snow plough, timber lorry, coach (`HeavyVehicles`), and where the ride is on a main road, by detail piece.
    private var heavyMeshes: [MeshResource] = [], mainRoads: [Int: Set<Int>] = [:]
    /// The turning wheels of motorcycles, tractors and their trailers with their radius, and a mesh for each form.
    private var vehicleWheels: [Int: [(entity: ModelEntity, radius: Float)]] = [:], vehicleWheelMeshes: [RoadVehicles.Wheel: MeshResource] = [:]
    private var bikeMeshes: [Int: [MeshResource]] = [:], bikesBuilding = false, bikeWheels: [Int: [ModelEntity]] = [:], carSpray = GroundPuffs(), spraySide: Float = 1
    /// Snow that drifts over the road, and leaves behind the wheel.
    private var drift = SnowDrift(), driftEntities: [ModelEntity] = [], driftMaterials: [UnlitMaterial] = [], driftOpen = false, driftCheck = 0.0
    private var whirl = LeafWhirl(), whirlEntities: [ModelEntity] = [], whirlMaterials: [UnlitMaterial] = [], whirlTrees = 0, whirlCheck = 0.0
    private var carStretch: ClosedRange<Double>?, carOpen = 0.0, carCheck = 0.0, roundabouts: [Int: [ClosedRange<Double>]] = [:]
    /// Hikers on the trails (`TrailWalkers`): the simulation, the entities and the side that each group steps to, the frames of the stride by look (the last one stands).
    private var walkers = TrailWalkers(), hikerEntities: [Int: [ModelEntity]] = [:], hikerSides: [Int: Double] = [:], dogs: [Int: ModelEntity] = [:], dogMeshes: [MeshResource] = [], hikerMeshes: [Int: [MeshResource]] = [:], hikersBuilding = false
    /// Marmots and chamois (`AlpineAnimals`) by piece of the way. `rise`: 0 on all fours ... 1 upright.
    private struct AlpineOne { var body: ModelEntity, head: ModelEntity?, animal: AlpineAnimals.Animal, rise: Float = 0, isUp = false }
    private var alpine: [Int: [AlpineOne]] = [:], alpineMeshes: [MeshResource] = [], alpineClock = 0.0, alpineCheck = 0.0
    /// Swans and ducks: the groups by window of the map, and those that swim.
    private var animalMeshesBuilding = Set<String>()
    /// People and flags at the finish: groups with some positions of the arms, one entity with all flags.
    private struct Crowd {
        var isPlaced = false, isBuilding = false, clock = 0.0, next = 0.0, count = 0
        var origin = SIMD3<Float>.zero, people: [[MeshResource]] = [], groups: [ModelEntity] = [], shapes: [MeshResource] = [], flags: ModelEntity?
    }
    private var crowd = Crowd()
    /// Snow and cracks on frozen lakes: the pictures (made once), their materials for the light of now, and the layers of each window of the map.
    private var icePixels: ([UInt8], [UInt8])?, iceMaterials: [UnlitMaterial]?, iceBuilding = false, windowIce: [Int: [MeshData]] = [:]
    /// Herons by window of the map; those that are shown, with the clock at which they flew off (`gone`: until the rider is far away).
    private struct HeronOne { var heron: Herons.Heron, body: ModelEntity, wings: [ModelEntity], start: Double? = nil, isGone = false, born: Double }
    private var lakeHerons: [Int: [Herons.Heron]] = [:], herons: [SIMD2<Int>: HeronOne] = [:], heronMeshes: [MeshResource] = [], heronCheck = 0.0
    private var lakeBirds: [Int: [WaterBirds.Group]] = [:], lakeLevels: [LakeKey: Double] = [:], windowLakes: [Int: [LakeKey: Double]] = [:], waterBirds: [SIMD2<Int>: [(entity: ModelEntity, bird: WaterBirds.Bird)]] = [:], waterBirdMeshes: [MeshResource] = [], waterBirdCheck = 0.0
    /// The tracks around the rider (`RailTraffic`), the detail pieces they were made of, and the train that is under way.
    private var railPaths: [RailTraffic.Path] = [], railPieces: Set<Int> = [], railBuilding = false, railCrossings: [LevelCrossingMesh.Crossing] = []
    private var train: RailTraffic.Train?, trainTime = 0.0, trainWait = 6.0, trainCheck = 0.0, trainCount = 0
    private var trainEntities: [ModelEntity] = [], trainMeshes: (first: MeshResource, other: MeshResource)?
    private struct Gate { var crossing: LevelCrossingMesh.Crossing, parts: [ModelEntity], arms: [(entity: ModelEntity, arm: CrossingGate.Arm)], lamps: [ModelEntity], state = CrossingGate.State.open }
    private var gates: [Gate] = [], headlightMaterial: UnlitMaterial?
    /// A shooting star, the time of the night sky, and the number of its slot with the direction of the ride at its beginning.
    private let meteor = ModelEntity()
    private var meteorClock = 30.0, meteorSlot = Int.min, meteorAhead = 0.0, meteorsFall = false
    /// Processor time of `step` (ms a frame): the mean of the last half second, the mean since the last change of settings, the longest frame of the half second.
    private var stepTime = (sum: 0.0, frames: 0, longest: 0.0), stepText = "-"
    private var balloons: [Int: (since: Double, list: [(entity: ModelEntity, flame: ModelEntity?, balloon: HotAirBalloons.Balloon)])] = [:]
    private var flame: (mesh: MeshResource, material: UnlitMaterial)?
    private var balloonMeshes: [MeshResource] = [], balloonClock = 0.0, balloonCheck = 0.0
    /// Boats by window of the map, and the animals of the chunks near the rider (`HerdLife`) with the parts that move.
    /// Paragliders by piece of the way, and the shine of the sun in front of the eye.
    private var gliders: [Int: [(entity: ModelEntity, glider: Paragliders.Glider)]] = [:], gliderMeshes: [MeshResource] = [], gliderCheck = 0.0
    private let glare = ModelEntity()
    private var glareProgram: UnlitMaterial.Program?, glareTexture: TextureResource?, glareCheck = 0.0, glareWanted: Float = 0, glareOpen: Float = 0, glareStep = -1
    private var boats: [Int: [(entity: ModelEntity, oars: [ModelEntity], wake: ModelEntity?, boat: LakeBoats.Boat)]] = [:], wakeMaterial: UnlitMaterial?
    /// The wakes of the boats of a window, by their places (`LakeBoats.Boat.cell`), made with its water.
    private var wakeMeshes: [Int: [SIMD2<Int>: MeshResource]] = [:], boatMeshes: [String: MeshResource] = [:]
    /// Places for reeds by window, the reeds around the rider and where they were made.
    private var reedBanks: [Int: [ReedBelt.Bank]] = [:], reeds: ModelEntity?, reedPlace: SIMD2<Double>?, reedsBuilding = false, reedTriangles = 0
    private var lakeBoats: [Int: [LakeBoats.Boat]] = [:], boatCheck = 0.0
    private struct Beast { var body: ModelEntity, head: ModelEntity, legs: [ModelEntity], animal: FieldLife.Animal, ground: Double, band: Int }
    private var herds: [Int: [FieldLife.Animal]] = [:], beasts: [Int: [Beast]] = [:], herdMeshes: [(body: MeshResource, head: MeshResource, leg: MeshResource)] = []
    private var herdClock = 0.0, herdCheck = 0.0
    /// Butterflies or fireflies near the rider, and where their mesh was made.
    private let insects = ModelEntity()
    private var insectGraphs: [Bool: ShaderGraphMaterial] = [:], insectKind: MeadowInsects.Kind?, insectPlace: Double?, insectTiles = 0, insectCount = 0
    /// Bats by piece of the way; seeds over the meadows; the material of the moths around the lamps (their meshes belong to the light of the lamps).
    private var bats: [Int: [(entity: ModelEntity, bat: Bats.Bat)]] = [:], batMeshes: [MeshResource] = [], batCheck = 0.0
    private let seeds = ModelEntity()
    /// Crystals that glint on the snow, and the snow that slides off conifers (the trees by road chunk).
    private let glints = ModelEntity()
    private var glintGraph: ShaderGraphMaterial?, glintProblem: String?, glintLoading = false, glintsShine = false, glintPlace: Double?, glintTiles = 0, glintCount = 0, glintsBuilding = false, glintOpen: Float = 0, glintWanted: Float = 0, glintStep = -1, glintCheck = 0.0
    private var slides = SnowSlides(), slideSnow = GroundPuffs(), snowTrees: [Int: [SnowSlides.Tree]] = [:]
    /// What else belongs to a detail piece.
    private struct DetailExtras: Sendable { var icicles = 0, fountains = 0, moving: [(kind: MovingKind, mesh: MeshData)] = [], homes: BuildingMesh.Homes? }
    /// Things of a detail piece that their material moves: each kind has one, loaded when it is first needed.
    private enum MovingKind: String, CaseIterable, Sendable {
        case fountain, sprinkler, laundry
        var graph: (path: String, text: String) { switch self {
        case .fountain: (WaterJetGraph.materialPath, WaterJetGraph.usda(.fountain))
        case .sprinkler: (WaterJetGraph.materialPath, WaterJetGraph.usda(.sprinkler))
        case .laundry: (LaundryGraph.materialPath, LaundryGraph.usda())
        } }
        var margin: Float { self == .laundry ? 0.5 : WaterJets.margin(self == .fountain ? .fountain : .sprinkler) }
    }
    private var movingGraphs: [MovingKind: ShaderGraphMaterial] = [:], movingLoading: Set<MovingKind> = [], movingProblem: String?, detailMoving: [Int: [(kind: MovingKind, entity: ModelEntity)]] = [:]
    /// Sprinklers, laundry and scarecrows by detail piece (`YardLife`): they need the land and the houses.
    private struct Yard { var stands: ModelEntity?, moving: [(kind: MovingKind, entity: ModelEntity)] = [], sprinklers = 0, lines = 0, scarecrows = 0, tiles = 0, isOpen = false, clear: Float = 0 }
    private var yards: [Int: Yard] = [:], yardBuilding = false, yardCheck = 0.0
    private var detailExtras: [Int: DetailExtras] = [:]
    private var floaterGraphs: [Floaters.Kind: ShaderGraphMaterial] = [:], floatersLoading: Set<Floaters.Kind> = [], floaterProblem: String?, seedsFly = false, seedPlace: Double?, seedTiles = 0, seedCount = 0, seedsBuilding = false, mothsFly = false
    /// Rings of the rain and of fish on the lakes.
    private let rings = ModelEntity()
    private var ringGraphs: [WaterRings.Kind: ShaderGraphMaterial] = [:], ringKind: WaterRings.Kind?, ringPlace: SIMD3<Float>?, ringCount = 0, ringLakes: [Int: [LakeBoats.Lake]] = [:]
    private var ringsLoading = false, ringProblem: String?, ringsBuilding = false
    private var insectsLoading = false, insectProblem: String?, insectsBuilding = false
    /// The birds by piece of the way, and their mesh.
    private var flights: [Int: [(entity: ModelEntity, bird: BirdFlight.Bird)]] = [:]
    private var birdMesh: MeshResource?
    private var birdClock = 0.0, birdCheck = 0.0
    /// The mist in the valleys, and where it was made for.
    private let mist = ModelEntity()
    private var mistGraph: ShaderGraphMaterial?
    private var mistMaterial: ShaderGraphMaterial?
    private var mistProblem: String?
    private var mistLoading = false, mistBuilding = false
    private var mistPlace: SIMD2<Double>?, mistTiles = 0
    /// How long it has been snowing (s), and how white everything is by now (`SettlingSnow.step`).
    private var snowClock = 0.0, snowStep = 0
    private var plainMask: TextureResource?
    /// Smoke of the chimneys by detail piece, and its material.
    private var detailSmoke: [Int: ModelEntity] = [:]
    private var smokeGraph: ShaderGraphMaterial?
    private var smokeMaterial: ShaderGraphMaterial?
    private var smokeProblem: String?
    private var smokeLoading = false
    /// The beam of the bike, where its surface starts (m along the route), and the red light.
    private let bikeBeam = ModelEntity(), tailLight = ModelEntity()
    private var beamMaterial: UnlitMaterial?
    private var beamStart: Double?, beamTiles = 0
    private var lampMaterial: UnlitMaterial?
    /// The leaves that fall in autumn: tiles like those of the rain, and the trees they fall from, by road chunk.
    private let leavesRoot = Entity()
    private var leafTiles: [ModelEntity] = []
    private var leafTrees: [Int: [FallingLeaves.Tree]] = [:]
    /// The materials (`true`: of the petals), the meshes, and what each tile shows now.
    private var leafGraphs: [Bool: ShaderGraphMaterial] = [:], leafMeshes: [FallingLeaves.Kind: MeshResource] = [:], leafKinds: [FallingLeaves.Kind?] = []
    /// The material of the glitter and the foam on the water, and what it looks like now.
    private var shineGraph: ShaderGraphMaterial?
    private var shineMaterial: ShaderGraphMaterial?
    private var shineProblem: String?
    private var shineLoading = false
    private var leafProblem: String?
    private var leafLoading = false
    private var leafClock = 0.0, leafCheck = 0.0
    private var cloudAngle = 0.0
    private var cloudNormalMaterial: (any Material)?
    private var cloudFlashMaterial: (any Material)?
    /// The material that draws the clouds for every pixel, its pattern, and the turn of the dome that its sun belongs to. What went wrong is in the
    /// report; the clouds are then a picture.
    private var cloudGraph: ShaderGraphMaterial?
    private var cloudPattern: TextureResource?
    private var cloudLoading = false
    private var cloudProblem: String?
    private var cloudSunAngle = 0.0
    private let rider = ModelEntity()
    private let frontWheel = ModelEntity()
    private let rearWheel = ModelEntity()
    /// Handlebar and hands (cycling) or swinging arms (running) in the first-person view; hangs on the camera.
    private let cockpit = ModelEntity()
    // Rain and snow: 12 copies of one tile of streaks or flakes on a world grid around the rider.
    private let precipitationRoot = Entity()
    private var precipitationTiles: [ModelEntity] = []
    private var precipitationKind: PrecipitationKind = .none
    private var precipitationClock = 0.0
    // Thunderstorm: flashes (sky, sun light, screen veil) and thunder after the flash.
    private var stormOn = false
    private var stormClock = 0.0
    private var nextStrike = 0
    private var pendingThunder: [(time: Double, distance: Double)] = []
    private var skyNormalMaterial: UnlitMaterial?
    private var skyFlashMaterial: UnlitMaterial?
    private var skyFlashing = false
    private var sunBaseIntensity: Float = 0
    private var lastFlash: Float = 0
    private let sound = LiveSound()
    /// The live view is on the screen (frames can still come in after it was left).
    private var isShown = true
    // Dust, spray or snow behind the rider: a fixed set of soft discs that face the camera.
    private var puffs = GroundPuffs()
    /// The confetti at the finish: when it was fired, and an entity for each piece while it is there.
    private var confetti: (pieces: FinishConfetti, time: Double)?
    private var confettiEntities: [ModelEntity] = []
    private var puffEntities: [ModelEntity] = []
    /// The materials of the puffs from hardly visible to full, for each kind (`puffMaterial`).
    /// The breath of the rider in the cold (`ColdBreath`).
    private var breath = GroundPuffs(), breathPhase = 0.0, breathWait = 0.0
    /// Of each kind one for every step of the opacity, made when it is needed: all 16 at once took up to 9 ms.
    private var puffMaterials: [GroundPuffKind: (base: UnlitMaterial, steps: [Int: UnlitMaterial])] = [:]
    private var puffTexture: TextureResource?
    private var rideText = "-"
    // The bolt in the sky while a strike flashes.
    private let bolt = ModelEntity()
    private var boltStrike = -1
    private var cockpitMeshes: [MeshResource] = []
    private var cockpitRunningMeshes: [MeshResource] = []
    private var cockpitFrame = -1
    var subscription: EventSubscription?

    // Route and terrain
    private var frame: LocalFrame?
    private var route: LocalRoute?
    private var sampler: TerrainSampler?
    /// Where the road leaves the ground (bridges, tunnels) near the rider, found again when the map or the terrain changes or the rider has moved on.
    private var roadLevels = RoadLevels()
    private var roadLevelsKey: (bridges: Int, tunnels: Int, tiles: Int, centre: Double)?
    /// 0 in the open, 1 in a tunnel: the sun light is dimmed with it.
    private var tunnelDark = 0.0
    /// The look of the colours now, on its way to that of the hour and the weather.
    private var gradingLook: GradingLook?
    /// Valley and mountains around, for the light in the air (`SunRays`).
    private var airAround = SunRays.Surroundings()
    private var environment: LiveEnvironment?
    private var generation = 0
    private var tileStatus: [TileID: TileStatus] = [:]
    private var wantedMeshed: Set<TileID> = []
    private var meshing: Set<TileID> = []
    private var terrainEntities: [TileID: ModelEntity] = [:]
    private var terrainTriangles: [TileID: Int] = [:]
    /// The surfaces of the drawn coarse tiles and the finer tiles they were cut for (`CoarseTerrain`).
    private var coarseTiles: [TileID: (mesh: CoarseMesh, cover: CoarseTerrain.Cover)] = [:]
    private var coarseMaterials: [TileID: UnlitMaterial] = [:]
    /// Fine tiles whose land cover has changed: they stay drawn until the new one is ready (the coarse ground could cover the road).
    private var staleTerrain: Set<TileID> = []
    private var chunks: [Int: [ModelEntity]] = [:]
    private var chunkTriangles: [Int: Int] = [:]
    /// The two plant meshes of a route chunk; one of them is shown (`SceneryDetail`). The second one is uploaded a moment after the first.
    private struct ChunkPlants {
        var near: ModelEntity?
        var distant: ModelEntity?
        var showsNear: Bool
        let nearTriangles: Int
        let distantTriangles: Int
        /// Road and rails.
        let otherTriangles: Int
    }
    private var chunkPlants: [Int: ChunkPlants] = [:]
    private var chunkBuilding: Set<Int> = []
    private var chunkBuildStarted: Date?
    private var chunkFailures = 0
    private var pendingLabels: [String] = []
    private var slowestJobMs = 0.0
    private var slowestJobLabel = ""
    /// What the main thread has done since the last frame and in the one before, and the jobs of each kind (`enqueue`) so far.
    private var workDone: [(kind: String, milliseconds: Double)] = [], workBefore: [(kind: String, milliseconds: Double)] = [], jobTimes: [String: (count: Int, sum: Double, longest: Double)] = [:]
    private var jobsRun = 0
    private var chunkRetryAfter: [Int: Date] = [:]

    // Materials
    /// How a stretch of the ride's way is drawn.
    private struct RoadLook: Hashable {
        var surface: RoadSurface
        var snowy: Bool
        /// The other streets of the map: all their looks are in one texture (`StreetTexture`).
        var isStreets = false
        static let streets = RoadLook(surface: .asphalt, snowy: false, isStreets: true)
    }
    /// The materials of the ride's way for each fog band (0 = none), made when they are needed: the textures are baked on the CPU.
    private struct RoadKey: Hashable { var look: RoadLook; var band: Int }
    private var roadMaterials: [RoadKey: any Material] = [:] { didSet { if roadMaterials.isEmpty { lookSerial += 1 } } }
    /// The part of the brightness of sunny ground that comes from the sun (what a shadow takes away); 0 = shadows are off and nothing is lit.
    private var shadowShare: Float = 0
    /// How free the sun is for the contact shadows: now, wanted, and the time to the next look.
    private var contactSun: (open: Float, wanted: Float, check: Double) = (0, 0, 0)
    /// The light that shows an untextured white surface facing it just as an unlit material does (measured, see `Plans/live-view-architecture.md`).
    private static let shadowSunLux: Float = 3140
    private static let shadowReach: Float = 120
    /// Soft shadows of what stands still (`ShadowRules`, `.softshadows`); the shadow maps of RealityKit are then for the rider and small things only.
    private var softMap: SoftShadowMap?
    private var softShadows = false
    private var sunlitGraph: ShaderGraphMaterial?, sunlitLoading = false, sunlitMissed = false, softProblem: String?
    private static let sunDiscBrightness: Float = 6
    /// The disc of the sun, brighter than the sky texture can be (white in a texture ends up light grey on the screen).
    private let sunDisc = ModelEntity()
    /// No light from an environment for the surfaces that the shadow sun lights (their shade is in the material).
    private let noEnvironment: Entity = {
        let entity = Entity()
        entity.components.set(ImageBasedLightComponent(source: .none))
        return entity
    }()
    /// The light of the sky for lit surfaces (`litSurfaces`), and whether they are lit at the moment.
    private let skyLight = Entity()
    private var surfacesLit: Bool { (model.settings.litSurfaces || model.settings.render.contains(.skylight)) && shadowShare > 0 && skyLightProblem == nil }
    /// The picture of the surroundings that is shown, the one that comes in its place (over some seconds, when the ground gets another colour), what they were made for,
    /// and how long that took (ms; the main thread goes on meanwhile).
    private var skyLightMap: EnvironmentResource?
    private var skyLightNext: (map: EnvironmentResource, clock: Double)?
    private var skyLightMade: (generation: Int, ground: SIMD3<Float>)?
    private var skyLightBuilding = false
    private var skyLightProblem: String?
    private var skyLightMilliseconds = 0.0
    /// Noise, relief, roughness and snow on the ground and the road: what the loaded graphs have.
    private var finish: SurfaceFinish = []
    /// One pixel for all materials that shine: whether the sun and the sky come to the rider (`SurfaceRoughness.openPixel`), and what it holds now.
    private var openPicture: TextureResource?, openCheck = 0.0, openWanted: Float = 1, openSun: Float = 1, openSteps = SIMD2(-1, -1)
    private var objectMaterial: (any Material)?
    /// The cyclist and the runner: bright, saturated colours carried by a glow of their own (the sun light is dimmed so that the sum does not wash out), never fogged or toned by the season.
    /// Unlit: the colours of the figure are shown as they are (lit, they were washed out by sun and tone mapping).
    private var figureMaterial: (any Material)?
    private var figureMaterials: [any Material]? {
        if let figureMaterial { return [figureMaterial] }
        if let objectMaterial { return [objectMaterial] }
        return nil
    }
    // Fog on scenery: one colour table (and road texture) per distance band, see SkyConditions.hazeBandEdges.
    private enum HazeKind { case road(RoadLook), palette, wall(Int), water, stream, plants }
    private struct HazeTarget { let entity: ModelEntity; let kind: HazeKind; var band: Int = -1 }
    private var hazeTargets: [ObjectIdentifier: HazeTarget] = [:]
    private var hazeObjectMaterials: [UnlitMaterial] = []
    /// The material of the plants with leaves and wind (unlit, lit), its two fixed textures, loaded once, and the finished ones by fog band (-1: no fog).
    /// What went wrong is in the report; the plants then have the material of all other things.
    private var plantGraphs: (unlit: ShaderGraphMaterial, lit: ShaderGraphMaterial)?
    private var plantTextures: (kinds: TextureResource, pattern: TextureResource)?
    private var plantLoadingSince: Date?
    private var plantProblem: String?
    /// The material of roads with chippings and rings of the rain (unlit, lit), and its pattern, loaded once.
    private var raggedRoad: ShaderGraphMaterial?
    private var roadGraphs: (unlit: ShaderGraphMaterial, lit: ShaderGraphMaterial)?
    private var roadPattern: TextureResource?
    /// The pictures of the fine relief of the ground and the road (`SurfaceRelief`), and the relief of the walls (`WallRelief`); each is made once.
    private struct ReliefTextures { var fine: TextureResource, wide: TextureResource }
    private var groundRelief: ReliefTextures?, roadRelief: ReliefTextures?
    private var wallRelief: WallRelief.Baked?, wallReliefMaps: [WallPattern: TextureResource] = [:], wallReliefLoading = false
    private var roadLoadingSince: Date?
    /// Pieces of road that were built before the graphs were there: they get theirs then.
    private var plainRoads: [(entity: ModelEntity, look: RoadLook)] = []
    private var roadProblem: String?
    private var plantMaterials: [Int: any Material] = [:]
    /// The textured wall materials of the houses: key band * 100 + wall colour of the palette (the texture is baked on the CPU, on demand).
    private var wallMaterials: [Int: any Material] = [:] { didSet { if wallMaterials.isEmpty { lookSerial += 1 } } }
    /// Counts how often the materials made on demand were thrown away: a texture that was prepared for the look before is of no use.
    private var lookSerial = 0
    private var hazeAmounts: [Float] = []
    private var hazeColour = SIMD3<Float>(repeating: 1)
    private var hazeClock = 0.0
    private var riderVariants: [MeshResource] = []
    private var runnerVariants: [MeshResource] = []
    private var appliedSport: LiveSport = .cycling
    private var wheelMesh: MeshResource?, carWheelMesh: MeshResource?
    private var riderFrame = -1
    private var pendingApply: [() -> Void] = []

    // OpenStreetMap land cover
    private enum OSMStatus { case loading, loaded, failed(Date) }
    private var landCover: LandCoverMap?
    private var osmStatus: [Int: OSMStatus] = [:]
    private var courseKey = ""
    private var courseSerial = 0
    private var osmWaitStart: Date?

    // Download of the whole course in advance
    /// A map answer of the course that the cache gets in advance (`key` is the cache key, `position` the distance along the route).
    private struct PrefetchItem {
        let key: String
        let position: Double
        let kind: Kind
        let index: Int
        enum Kind { case window, detail, roads, stairs }
    }
    private var prefetchTask: Task<Void, Never>?
    private var terrainPrefetchComplete = false
    private var osmPrefetchItems: [PrefetchItem] = []
    private var osmPrefetchDone = Set<String>()
    private var osmPrefetching = false
    private var osmPrefetchRetryAfter: Date?
    /// Changes with every course and every cleared cache, so that an answer of an older task is ignored.
    private var prefetchSerial = 0
    private var osmWater: [Int: OSMData] = [:]
    /// The ways the route can follow, from the land windows (only those with a surface) and from the detail pieces (all), and what the route
    /// follows in each 1 km piece (`RideWayMatcher`). Together they give `surfaces`.
    private var windowWays: [Int: [RideWay]] = [:]
    private var detailWays: [Int: [RideWay]] = [:]
    private var waySamples: [Int: [RouteSurfaces.Sample?]] = [:]
    private var surfaces = RouteSurfaces(fallback: .asphalt)
    private var waterEntities: [Int: ModelEntity] = [:]
    private var waterComplete: [Int: Bool] = [:]
    /// Where the ride goes through open water, by window.
    /// Rivers and streams by window, their materials by fog band, and how long the water has been running.
    private var streamEntities: [Int: ModelEntity] = [:]
    private var streamMaterials: [Int: any Material] = [:] { didSet { if streamMaterials.isEmpty { lookSerial += 1 } } }
    private var streamClock = 0.0
    // Dense grass beside the way, in pieces of `GrassMesh.length` near the rider
    private struct GrassPiece { var entity: ModelEntity?; var triangles = 0; var hasDetails = false; var hasLand = false; var isStale = false }
    private var grassPieces: [Int: GrassPiece] = [:]
    private var grassBuilding = false
    private var grassRetryAfter: [Int: Date] = [:]
    /// What stands in the way of the grass, by detail piece, with what was known when it was made.
    private var grassObstacles: [Int: (hasDetails: Bool, hasLand: Bool, obstacles: GrassMesh.Obstacles)] = [:]
    /// The textures of the finest terrain tiles, the pattern on them, and the materials that show it (unlit, lit), loaded once when the view starts.
    /// Tiles that are drawn before that get it afterwards; what went wrong is in the report, and the ground then has its colours alone.
    private var groundTextures: [TileID: (base: TextureResource, mask: TextureResource)] = [:]
    private var groundPattern: TextureResource?
    private var groundMaterials: (unlit: ShaderGraphMaterial, lit: ShaderGraphMaterial)?
    private var groundLoading = false
    private var groundProblem: String?
    /// The drawn colours of the finest terrain tiles.
    private var groundPictures: [TileID: GroundPicture] = [:]
    /// Goes up with every fine tile that is drawn: grass that was being built meanwhile is built once more.
    private var groundSerial = 0
    /// The materials with moving blades (unlit, lit), loaded once; what went wrong with them (for the report). Without them the grass stands still.
    private var grassMaterials: (unlit: ShaderGraphMaterial, lit: ShaderGraphMaterial)?
    private var grassLoading = false
    private var grassProblem: String?
    private var grassMilliseconds = 0.0
    private var waterFords: [Int: [ClosedRange<Double>]] = [:]
    /// For `ParticleGroup`: the puddles of each chunk, and what the wheels throw up now.
    private var puddlePlaces: [Int: [PuddleMesh.Place]] = [:], thrownKind: GroundPuffKind?
    private var waterBuilding: Set<Int> = []
    private var waterTileCount: [Int: Int] = [:]
    private var waterPieceCount: [Int: Int] = [:]
    // OpenStreetMap details (buildings, trees, streets, railways) in pieces of 1 km along the route
    private var osmDetailStatus: [Int: OSMStatus] = [:]
    private var osmDetailData: [Int: OSMData] = [:]
    private var detailEntities: [Int: ModelEntity] = [:]
    /// The textured walls of a detail piece, one entity per wall colour.
    private var detailWallEntities: [Int: [ModelEntity]] = [:]
    /// Wind turbine and windmill rotors of a detail piece: one entity each, turned about its hub every frame.
    private struct SpinningRotor { let entity: ModelEntity; let axis: SIMD3<Float>; let radiansPerSecond: Float }
    private var detailRotors: [Int: [SpinningRotor]] = [:]
    /// The traffic lights of a detail piece with an entity for each of the three lamps.
    private var detailLights: [Int: [(light: TrafficLight, lamps: [ModelEntity])]] = [:]
    private var rotorClock = 0.0
    /// The lifts of every detail piece; neighbouring pieces bring the same ones.
    private var detailLifts: [Int: [LiftLine]] = [:]
    /// The lifts in the picture, each once, with an entity for every cabin or chair.
    private struct DrawnLift { let line: LiftLine; var carriers: [ModelEntity] }
    private var drawnLifts: [DrawnLift] = []
    private var liftMeshes: [LiftCarrier: MeshResource] = [:]
    private var liftClock = 0.0
    /// Where their triangles are counted in `chunkTriangles`.
    private static let liftTriangles = -1_000_000
    private var detailComplete: [Int: Bool] = [:]
    private var detailBuilding: Set<Int> = []
    private var detailTileCount: [Int: Int] = [:]
    /// How many elevation tiles have ever arrived. (Not how many there are: after a jump old ones go while new ones come, and the number can be the
    /// same again. Houses that were built on coarse heights then hung in the air for good.)
    private var tilesArrived = 0
    // The other roads in the distance (every usual class within 1.5 km of a 4 km window)
    private var osmFarStatus: [Int: OSMStatus] = [:]
    private var osmFarStreets: [Int: [OSMStreet]] = [:]
    // The stairs near the route: the state of every 20 km question, and the stairs by detail piece (they are built with its mesh).
    private var osmStairStatus: [Int: OSMStatus] = [:]
    private var pieceStairs: [Int: [OSMStairs]] = [:]
    /// Stairs that the ride climbs, by detail piece: the rider stands on their steps.
    private var detailClimbs: [Int: [StairMesh.Climb]] = [:]
    /// The lettering on the signs of a detail piece (shown near the rider only: nobody can read it from further away, and it has no fog bands).
    private var detailLabels: [Int: ModelEntity] = [:]
    /// What the effects on the finished picture need to know.
    let picture = PictureState()
    /// The material that mirrors the sky, loaded once when it is wanted; the pictures of the sky for it; what went wrong with it (for the report).
    private var mirror: ShaderGraphMaterial?
    private var mirrorLoading = false
    private var mirrorProblem: String?
    private var mirrorSky: (sky: TextureResource, clouds: TextureResource?)?
    private var waterMaterials: [Int: any Material] = [:]
    /// The land in the mirror of the lakes (render feature `mirror`; the old test switch shows the sky only).
    private(set) var landMirror: MirrorRender?
    private var landMirrorMaking = false
    /// A running measurement (`LoadMeasure`).
    var probe: LoadProbe?, measuring: Task<Void, Never>?
    var waterSurfaces: [Entity] { Array(waterEntities.values) + Array(streamEntities.values) }
    var isBuilding: Bool { !pendingApply.isEmpty || !chunkBuilding.isEmpty || !meshing.isEmpty }
    var distanceNow: Double { distance }
    /// The sky in the wet road is a part of its shader graph.
    private var roadMirrors = false
    private var hasMirror: Bool { model.settings.reflections || model.settings.render.contains(.mirror) }
    /// The full colours of the table alone (one row): the meshes point at other rows when shadows are on.
    private var mirrorColours: TextureResource?
    /// Whether the view has them switched on (set only on a change: a new effect compiles its shader again).
    var pictureEffectsShown = false
    /// Pictures since the view was made; the effects wait for some of them.
    var framesDrawn = 0
    var isDrawing: Bool { framesDrawn >= 20 }
    private var farEntities: [Int: ModelEntity] = [:]
    private var farComplete: [Int: Bool] = [:]
    private var farBuilding: Set<Int> = []
    private var farTileCount: [Int: Int] = [:]
    private var appliedSettings = PlaygroundModel.Settings()

    // Motion and measurements
    private var distance = 0.0
    private var smoothedTarget: SIMD2<Double>?
    private var crankPhase = 0.0
    private var wheelAngle = 0.0
    private var smoothedPitch = 0.0
    private var smoothedLean = 0.0
    /// How fast the camera goes and turns, for the motion blur.
    private var cameraMovement = CameraMovement()
    private var lastHeading: Double?
    private static let crankFrames = 12
    private var lastGround: Double = 800
    private var streamingClock = 0.0
    private var metricsClock = 0.0
    private var recorder = FrameRecorder()
    private var waiting = 0.0
    private var waitingNow = false
    private var peakMemory = 0.0
    private var worstThermal = 0
    private var trianglesText = ""

    init(model: PlaygroundModel) {
        self.model = model
    }

    // MARK: Setup

    func install() {
        camera.camera.near = 0.3
        camera.camera.far = 300_000
        camera.camera.fieldOfViewInDegrees = 60
        root.addChild(camera)
        camera.addChild(cockpit)
        camera.addChild(glare)
        glare.isEnabled = false
        glare.components.set(DynamicLightShadowComponent(castsShadow: false))
        cockpit.isEnabled = false
        root.addChild(precipitationRoot)
        root.addChild(bolt)
        bolt.isEnabled = false
        root.addChild(sun)
        root.addChild(noEnvironment)
        root.addChild(skyLight)
        sky.addChild(sunDisc)
        sky.addChild(stars)
        sky.addChild(moon)
        root.addChild(halo)
        halo.isEnabled = false
        halo.components.set(ModelSortGroupComponent(group: skyOrder, order: 0))
        root.addChild(meteor)
        meteor.isEnabled = false
        meteor.components.set(ModelSortGroupComponent(group: skyOrder, order: 0))
        root.addChild(leavesRoot)
        root.addChild(sky)
        root.addChild(cloudSky)
        cloudSky.components.set(ModelSortGroupComponent(group: skyOrder, order: 1))
        root.addChild(rainbow)
        root.addChild(insects)
        root.addChild(rings)
        root.addChild(seeds)
        root.addChild(glints)
        rainbow.isEnabled = false
        cloudSky.isEnabled = false
        root.addChild(terrainRoot)
        root.addChild(sceneryRoot)
        root.addChild(rider)

        if let mesh = try? MeshResource.generate(from: [descriptor(SkyDomeMesh.build(radius: 120_000, rings: 24, segments: 48, flipV: model.settings.flipV), name: "sky")]) {
            sky.model = ModelComponent(mesh: mesh, materials: [UnlitMaterial(color: .gray)])
        }
        riderVariants = (0..<Self.crankFrames).compactMap { index in
            let angle = RiderMotion.crankAngle(phase: Double(index) / Double(Self.crankFrames))
            return try? MeshResource.generate(from: [figureDescriptor(RiderMesh.build(crankAngle: angle, withWheels: false), name: "rider \(index)")])
        }
        runnerVariants = (0..<Self.crankFrames).compactMap { index in
            try? MeshResource.generate(from: [figureDescriptor(RunnerMesh.build(phase: Double(index) / Double(Self.crankFrames)), name: "runner \(index)")])
        }
        if let handlebar = try? MeshResource.generate(from: [figureDescriptor(CockpitMesh.cycling(), name: "handlebar")]) { cockpitMeshes = [handlebar] }
        cockpitRunningMeshes = (0..<Self.crankFrames).compactMap { index in
            try? MeshResource.generate(from: [figureDescriptor(CockpitMesh.running(phase: Double(index) / Double(Self.crankFrames)), name: "arms \(index)")])
        }
        wheelMesh = try? MeshResource.generate(from: [figureDescriptor(RiderMesh.wheel(), name: "wheel")])
        frontWheel.position = RiderMesh.frontAxle
        rearWheel.position = RiderMesh.rearAxle
        rider.addChild(frontWheel)
        rider.addChild(tailLight)
        bikeBeam.isEnabled = false
        root.addChild(bikeBeam)
        mist.isEnabled = false
        root.addChild(mist)
        rider.addChild(rearWheel)
        updateRiderModel()

        if route != nil { rebuildAll() }
    }

    /// Starts a new course: everything is cleared and streamed again from the start.
    func setCourse(title: String, points: [GeoPoint]) {
        guard points.count >= 2 else { return }
        let frame = LocalFrame(origin: points[0])
        let route = LocalRoute(points: points, frame: frame, spacing: 3, smoothing: 3)
        guard !route.isEmpty else { return }
        self.frame = frame
        self.route = route
        distance = 0
        smoothedTarget = nil
        lastGround = points[0].elevation ?? 800
        recorder.reset()
        waiting = 0
        peakMemory = 0
        worstThermal = 0
        model.courseTitle = title
        model.courseMeters = route.totalMeters
        model.courseTrack = CourseTrack(points: points)
        model.distance = 0
        model.status = "Loading terrain…"
        courseSerial += 1
        courseKey = "\(title.filter { $0.isLetter || $0.isNumber })-\(points.count)"
        osmStatus = [:]
        osmWaitStart = nil
        osmWater = [:]
        resetSurfaces()
        osmDetailStatus = [:]
        osmDetailData = [:]
        osmFarStatus = [:]
        osmFarStreets = [:]
        osmStairStatus = [:]
        pieceStairs = [:]
        resetLandCover()
        // The height sampler belongs to the frame of the course: a new course has a new origin, and the old sampler would look up
        // heights at the wrong place (the first course worked, every later one never found terrain under its road).
        sampler = nil
        airAround = SunRays.Surroundings()
        roadLevels = RoadLevels()
        roadLevelsKey = nil
        tunnelDark = 0
        tileStatus = [:]
        rebuildAll()
        startPrefetch()
    }

    private func resetSurfaces() {
        puffs.reset()
        clearConfetti()
        grassObstacles = [:]
        windowWays = [:]
        detailWays = [:]
        waySamples = [:]
        surfaces = RouteSurfaces(fallback: model.settings.surface)
    }

    private func resetLandCover() {
        guard let route else { return }
        let b = OSMWindows.courseBounds(route: route)
        landCover = LandCoverMap(minEast: b.minEast, minNorth: b.minNorth, maxEast: b.maxEast, maxNorth: b.maxNorth)
    }

    func pause() {
        model.isPlaying = false
        isShown = false
        sound.stop()
    }

    /// The live view is back on the screen.
    func resume() { isShown = true }

    func clearCache() async {
        await TerrainTileLoader.shared.clearCache()
        await OverpassLoader.shared.clearCache()
        resetMapData()
        rebuildAll()
        startPrefetch()
    }

    // MARK: Download of the whole course in advance

    /// Puts everything the course needs into the disk cache, in the background: all elevation tiles (`CoursePrefetch.terrainTiles`, four at a
    /// time) and all land cover windows and detail pieces (one request at a time, from `updateOSM` when the rider's own needs are served). A
    /// course that has been opened once then needs no network, also after the app was closed (the cache is kept on the disk).
    private func startPrefetch() {
        prefetchSerial += 1
        prefetchTask?.cancel()
        prefetchTask = nil
        terrainPrefetchComplete = false
        osmPrefetching = false
        osmPrefetchRetryAfter = nil
        osmPrefetchDone = []
        osmPrefetchItems = []
        model.prefetchTilesDone = 0
        model.prefetchTilesTotal = 0
        model.prefetchMapDone = 0
        model.prefetchMapTotal = 0
        guard let route else { return }
        var items: [PrefetchItem] = []
        for k in 0..<OSMWindows.count(route: route) {
            items.append(PrefetchItem(key: "\(courseKey)-w\(k)-v6", position: Double(k) * OSMWindows.length, kind: .window, index: k))
            items.append(PrefetchItem(key: "\(courseKey)-r\(k)-v1", position: Double(k) * OSMWindows.length, kind: .roads, index: k))
        }
        for j in 0..<OSMDetails.count(route: route) {
            items.append(PrefetchItem(key: "\(courseKey)-d\(j)-v6", position: Double(j) * OSMDetails.length, kind: .detail, index: j))
        }
        for k in 0..<OSMStairWindows.count(route: route) {
            items.append(PrefetchItem(key: "\(courseKey)-s\(k)-v1", position: Double(k) * OSMStairWindows.length, kind: .stairs, index: k))
        }
        osmPrefetchItems = items
        startTerrainPrefetch()
    }

    private func startTerrainPrefetch() {
        guard prefetchTask == nil, !terrainPrefetchComplete, let route, let frame else { return }
        let tiles = CoursePrefetch.terrainTiles(route: route, frame: frame)
        model.prefetchTilesTotal = tiles.count
        let serial = prefetchSerial
        prefetchTask = Task {
            var pending = tiles
            var done = 0
            while !pending.isEmpty {
                var failed: [TileID] = []
                for start in stride(from: 0, to: pending.count, by: 4) {
                    if Task.isCancelled { return }
                    let batch = Array(pending[start..<min(start + 4, pending.count)])
                    let results = await withTaskGroup(of: (TileID, Bool).self) { group -> [(TileID, Bool)] in
                        for id in batch { group.addTask { (id, await TerrainTileLoader.shared.prefetch(id)) } }
                        var collected: [(TileID, Bool)] = []
                        for await result in group { collected.append(result) }
                        return collected
                    }
                    for (id, ok) in results {
                        if ok { done += 1 } else { failed.append(id) }
                    }
                    if Task.isCancelled || serial != prefetchSerial { return }
                    model.prefetchTilesDone = done
                }
                pending = failed
                // Tiles that could not be had (no network) are tried again after half a minute.
                if !pending.isEmpty { try? await Task.sleep(for: .seconds(30)) }
                if Task.isCancelled || serial != prefetchSerial { return }
            }
            terrainPrefetchComplete = true
            prefetchTask = nil
        }
    }

    /// The next map answer of the course that is not in the cache yet, nearest ahead of the rider first (and then those behind). One request
    /// at a time; after a failure the next try comes after a minute.
    private func prefetchOSMAhead(route: LocalRoute, frame: LocalFrame) {
        guard !osmPrefetching else { return }
        if let retry = osmPrefetchRetryAfter, Date() < retry { return }
        var best: PrefetchItem?
        var bestDistance = Double.infinity
        for item in osmPrefetchItems where !osmPrefetchDone.contains(item.key) {
            let status: OSMStatus?
            switch item.kind {
            case .window: status = osmStatus[item.index]
            case .detail: status = osmDetailStatus[item.index]
            case .roads: status = osmFarStatus[item.index]
            case .stairs: status = osmStairStatus[item.index]
            }
            if case .loaded? = status {
                osmPrefetchDone.insert(item.key)
                continue
            }
            let ahead = item.position >= distance - 1000 ? item.position - distance : item.position - distance + route.totalMeters + 1000
            if ahead < bestDistance {
                best = item
                bestDistance = ahead
            }
        }
        model.prefetchMapDone = osmPrefetchDone.count
        guard let item = best else { return }
        osmPrefetching = true
        let serial = prefetchSerial
        Task {
            let ok: Bool
            switch item.kind {
            case .window:
                let box = OSMWindows.box(route: route, index: item.index, frame: frame)
                ok = await OverpassLoader.shared.prefetch(key: item.key, south: box.south, west: box.west, north: box.north, east: box.east)
            case .detail:
                let corridor = OSMDetails.corridor(route: route, index: item.index, frame: frame)
                ok = await OverpassLoader.shared.prefetchDetails(key: item.key, corridor: corridor)
            case .roads:
                let corridor = OSMWindows.corridor(route: route, index: item.index, frame: frame)
                ok = await OverpassLoader.shared.prefetchRoads(key: item.key, corridor: corridor)
            case .stairs:
                let corridor = OSMStairWindows.corridor(route: route, index: item.index, frame: frame)
                ok = await OverpassLoader.shared.prefetchStairs(key: item.key, corridor: corridor)
            }
            guard serial == prefetchSerial else { return }
            osmPrefetching = false
            if ok {
                osmPrefetchDone.insert(item.key)
                model.prefetchMapDone = osmPrefetchDone.count
            } else {
                osmPrefetchRetryAfter = Date().addingTimeInterval(60)
            }
        }
    }

    /// Forgets what has been read from OpenStreetMap (the downloads on disk stay) so that it is read and painted again.
    private func resetMapData() {
        courseSerial += 1
        osmStatus = [:]
        osmWaitStart = nil
        osmWater = [:]
        resetSurfaces()
        osmDetailStatus = [:]
        osmDetailData = [:]
        osmFarStatus = [:]
        osmFarStreets = [:]
        osmStairStatus = [:]
        pieceStairs = [:]
        resetLandCover()
    }

    // MARK: Environment and rebuild

    /// Clears everything built so far and starts again with the current settings (the heights that are loaded stay).
    private func rebuildAll() {
        guard let frame else { return }
        generation += 1
        pendingApply.removeAll()
        let settings = model.settings
        appliedSettings = settings
        surfaces.fallback = settings.surface
        assembleSurfaces(rebuild: false)
        let environment = LiveEnvironment(setting: settings.season, time: settings.time, customHour: settings.customHour,
                                          latitude: frame.origin.latitude, weather: settings.weather)
        self.environment = environment
        shadowShare = settings.hasShadows ? SunLight.shadowShare(environment: environment) : 0
        var wanted = SurfaceFinish(settings.render)
        let wasSoft = softShadows
        prepareSoftShadows(environment)
        if wasSoft != softShadows { (plantGraphs, grassMaterials) = (nil, nil) }          // (their lit forms are others)
        if !SnowGlow.shows(environment) { wanted.remove(.snowGlow) }
        // (Under the snow of winter there is no noise to see: it would only cost time.)
        if environment.season == .winter { wanted.remove(.noise) }
        let wet = settings.render.contains(.mirror) && settings.weather.precipitation == .rain
        if wanted != finish || wet != roadMirrors || wasSoft != softShadows {
            // (The parts of the finish are in the shader graphs themselves.)
            roadMirrors = wet
            finish = wanted
            (groundMaterials, roadGraphs, raggedRoad, groundProblem, roadProblem) = (nil, nil, nil, nil, nil)
        }

        for entity in terrainEntities.values { entity.removeFromParent() }
        for entity in waterEntities.values { entity.removeFromParent() }
        waterEntities = [:]
        landMirror?.clear()
        for entity in streamEntities.values { entity.removeFromParent() }
        streamEntities = [:]
        for piece in grassPieces.values { piece.entity?.removeFromParent() }
        grassPieces = [:]
        grassBuilding = false
        grassRetryAfter = [:]
        groundPictures = [:]
        groundTextures = [:]
        plantMaterials = [:]
        if settings.treeDetail { loadPlantMaterials() }
        if settings.roadDetail { loadRoadMaterials() }
        if settings.groundDetail { loadGroundMaterials() }
        if settings.render.contains(.normals) { loadWallRelief() }
        waterFords = [:]
        puddlePlaces = [:]
        lakeBoats = [:]
        lakeBirds = [:]
        lakeHerons = [:]
        lakeLevels = [:]
        windowLakes = [:]
        ringLakes = [:]
        windowIce = [:]
        reedBanks = [:]
        reedPlace = nil
        reeds?.removeFromParent()
        reeds = nil
        waterComplete = [:]
        waterBuilding = []
        waterTileCount = [:]
        waterPieceCount = [:]
        for entity in detailEntities.values { entity.removeFromParent() }
        detailEntities = [:]
        for entity in Array(detailLamps.values) + Array(detailSmoke.values) { entity.removeFromParent() }
        for entity in detailBeacons.values { entity.removeFromParent() }
        detailBeacons = [:]
        for one in detailMoving.values.joined() { one.entity.removeFromParent() }
        detailMoving = [:]
        for j in Array(yards.keys) { removeYard(j) }
        detailSmoke = [:]
        detailLamps = [:]
        leafTrees = [:]
        snowTrees = [:]
        detailExtras = [:]
        slides.reset()
        slideSnow.reset()
        for entities in detailWallEntities.values { for entity in entities { entity.removeFromParent() } }
        detailWallEntities = [:]
        for rotors in detailRotors.values { for rotor in rotors { rotor.entity.removeFromParent() } }
        detailRotors = [:]
        for lights in detailLights.values { for light in lights { for lamp in light.lamps { lamp.removeFromParent() } } }
        detailLights = [:]
        detailLifts = [:]
        detailClimbs = [:]
        for entity in detailLabels.values { entity.removeFromParent() }
        detailLabels = [:]
        assembleLifts()
        liftMeshes = [:]            // (their texture coordinates and normals follow the settings)
        detailComplete = [:]
        detailBuilding = []
        detailTileCount = [:]
        for entity in farEntities.values { entity.removeFromParent() }
        farEntities = [:]
        farComplete = [:]
        farBuilding = []
        farTileCount = [:]
        for entities in chunks.values { for entity in entities { entity.removeFromParent() } }
        hazeTargets = [:]
        plainRoads = []
        terrainEntities = [:]
        terrainTriangles = [:]
        coarseTiles = [:]
        coarseMaterials = [:]
        staleTerrain = []
        chunks = [:]
        chunkTriangles = [:]
        chunkBuilding = []
        chunkRetryAfter = [:]
        meshing = []
        if sampler == nil { sampler = TerrainSampler(frame: frame) }
        sampler?.steps[14] = settings.nearStep
        sampler?.detail = route.map { TerrainDetail(route: $0, frame: frame, nearStep: settings.nearStep) }

        camera.components.set(OcclusionCullingComponent(isEnabled: settings.occlusionCulling))
        root.components.set(OcclusionCullingComponent(isEnabled: settings.occlusionCulling))
        // (With it the body of the rider went missing: the figure is always drawn.)
        rider.components.set(OcclusionCullingComponent(isEnabled: false))
        (snowClock, snowStep) = (0, 0)          // (before the colours are made)
        configureCloudShadows(environment)
        applyLookMaterials(environment)
        configurePrecipitation(settings.weather.precipitation)
        configureStorm(on: settings.weather.hasLightning)
        updateSun(environment)
        configureNight(environment)
        configureLeaves()
        configureShine()
        configureIce()
        configureBikeLight()
        configureSmoke()
        configureMist()
        clearBirds()
        configureRainbow(environment)
        configureHalo(environment)
        configureAircraft(environment)
        configureMeteors(environment)
        clearBalloons()
        clearGliders()
        configureGlare(environment)
        clearBoats()
        clearHerds()
        clearTraffic()
        clearTrailLife()
        clearWaterBirds()
        clearFinishCrowd()
        clearBats()
        for group in groups { group.clear() }
        batMeshes = []
        waterBirdMeshes = []
        heronMeshes = []
        hikerMeshes = [:]
        dogMeshes = []
        alpineMeshes = []
        bikeMeshes = [:]
        carWheelMesh = nil
        carMeshes = [:]          // (their texture coordinates follow the settings)
        trainMeshes = nil
        headlightMaterial = nil
        configureInsects(environment)
        configureRings(environment)
        configureFloaters(environment)
        configureGlints(environment)
        prepareThings()
        streamingClock = 10          // stream at once
    }

    private func applyLookMaterials(_ environment: LiveEnvironment) {
        let settings = model.settings
        // Sky (sun and colours) and, on top of it, the clouds as a second dome that can turn.
        let skyPixels = SkyBaker.bake(width: 1024, height: 384, environment: environment, layer: .base)
        let cloudPixels = SkyBaker.bake(width: 1024, height: 384, environment: environment, layer: .clouds)
        let flashColour = SIMD3<Float>(0.9, 0.94, 1)
        skyFlashMaterial = nil
        cloudFlashMaterial = nil
        cloudNormalMaterial = nil
        skyFlashing = false
        mirrorSky = nil
        waterMaterials = [:]
        streamMaterials = [:]
        if hasMirror { loadMirror() }
        if let texture = try? makeTexture(rgba: skyPixels, width: 1024, height: 384, mipmaps: false) {
            mirrorSky = (texture, nil)
            var material = UnlitMaterial()
            material.color = .init(tint: .white, texture: .init(texture))
            sky.model?.materials = [material]
            skyNormalMaterial = material
            if settings.weather.hasLightning,
               let lit = try? makeTexture(rgba: HazeTint.apply(rgba: skyPixels, colour: flashColour, amount: 0.7), width: 1024, height: 384, mipmaps: false) {
                var flashMaterial = UnlitMaterial()
                flashMaterial.color = .init(tint: .white, texture: .init(lit))
                skyFlashMaterial = flashMaterial
            }
        }
        cloudSky.isEnabled = false
        if environment.sky.cloudCover > 0.001,
           let texture = try? makeTexture(rgba: cloudPixels, width: 1024, height: 384, mipmaps: false, alpha: true) {
            func cloudMaterial(_ texture: TextureResource) -> UnlitMaterial {
                var material = UnlitMaterial()
                material.color = .init(tint: .white, texture: .init(texture))
                material.blending = .transparent(opacity: .init(floatLiteral: 1))
                return material
            }
            cloudNormalMaterial = cloudMaterial(texture)
            mirrorSky?.clouds = texture
            cloudSky.model?.materials = [cloudMaterial(texture)]
            if settings.weather.hasLightning,
               let lit = try? makeTexture(rgba: HazeTint.apply(rgba: cloudPixels, colour: flashColour, amount: 0.8), width: 1024, height: 384,
                                          mipmaps: false, alpha: true) {
                cloudFlashMaterial = cloudMaterial(lit)
            }
            if settings.cloudDetail { drawClouds(environment) }
            cloudSky.isEnabled = true
        }
        if let mesh = try? MeshResource.generate(from: [descriptor(SkyDomeMesh.build(radius: 120_000, rings: 24, segments: 48, flipV: settings.flipV), name: "sky")]) {
            sky.model?.mesh = mesh
        }
        if let mesh = try? MeshResource.generate(from: [descriptor(SkyDomeMesh.build(radius: 119_000, rings: 24, segments: 48, flipV: settings.flipV), name: "clouds")]) {
            cloudSky.model = ModelComponent(mesh: mesh, materials: cloudNormalMaterial.map { [$0] } ?? [UnlitMaterial()])
        }
        puffMaterials = [:]
        // Road
        roadMaterials = [:]
        wallMaterials = [:]
        // Plants, rocks and houses: one colour table with a row per brightness. They are not lit by the scene: lit (sun plus a glow, tone mapped)
        // the green of the trees turned white in clear weather. The shading comes from the table (the row follows the direction a face looks at,
        // see `descriptor(_:name:shaded:)`), the time of day from the same factor as the ground and the road.
        if let texture = try? makeTexture(rgba: colourTable(environment),
                                          width: ObjectPalette.count, height: ObjectPalette.shadeRows, mipmaps: false) {
            mirrorColours = hasMirror ? try? makeTexture(rgba: Array(colourTable(environment).prefix(ObjectPalette.count * 4)),
                                                                       width: ObjectPalette.count, height: 1, mipmaps: false) : nil
            objectMaterial = objectTableMaterial(environment) ?? objectSurface(texture: texture)
            if let figureTexture = try? makeTexture(rgba: ObjectPalette.figureShadedRGBA(season: environment.season, factor: 1 - 0.45 * NightSky.stars(sunElevation: environment.sunElevation)), width: ObjectPalette.count, height: ObjectPalette.shadeRows, mipmaps: false) {
                // Lit (sun light plus a glow), the figure still looked washed out, so it is not lit at all: the colours of its palette are drawn as
                // they are, in sun, fog, rain and snow.
                figureMaterial = objectSurface(texture: figureTexture)
            }
            updateRiderModel()
            var plain = UnlitMaterial()
            plain.color = .init(tint: .white, texture: .init(texture))
            buildHazeMaterials(environment, base: plain)
        }
    }

    /// The colour table of the plants and things at this time of day, with the sky in the puddles.
    private func colourTable(_ environment: LiveEnvironment) -> [UInt8] {
        let light = SunLight.unlitFactor(elevation: environment.sunElevation)
        let puddle = PuddleMesh.colour(horizon: SkyBaker.horizonColor(sunElevation: environment.sunElevation, sky: environment.sky), light: light)
        let table = ObjectPalette.shadedRGBA(season: environment.season, factor: light, puddle: puddle, night: NightSky.lamps(sunElevation: environment.sunElevation))
        return SettlingSnow.whiten(table: model.settings.roadGroup.reflectors ? RoadPosts.darken(table: table) : table, amount: SettlingSnow.amount(step: snowStep), light: light)
    }

    /// The material of the finest terrain and the road. With shadows on, `shadowShare` of its brightness comes from the sun and the rest is a glow
    /// of its own; the mesh has normals that point at the sun everywhere (`receiveShadows`), because the textures hold the relief shading
    /// already. So ground in the sun looks as it does unlit, and only shadows change it.
    /// `lit`: all of its light comes from the sun and the sky (walls, with `litSurfaces`).
    private func groundMaterial(tint: Float, texture: MaterialParameters.Texture, lit: Bool = false) -> any Material {
        let colour = UIColor(white: CGFloat(tint), alpha: 1)
        guard shadowShare > 0 else {
            var material = UnlitMaterial()
            material.color = .init(tint: colour, texture: texture)
            return material
        }
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: colour, texture: texture)
        if !lit { material.emissiveColor = .init(color: .black, texture: texture) }          // (a colour would be used in place of the texture)
        material.emissiveIntensity = lit ? 0 : (1 - shadowShare) * SunLight.linear(tint)
        material.roughness = .init(floatLiteral: lit ? 0.85 : 1)
        material.metallic = .init(floatLiteral: 0)
        material.specular = .init(floatLiteral: lit ? 0.08 : 0)
        return material
    }

    /// The material of the figure (and of everything without shadows). RealityKit lets only lit materials cast shadows, so with shadows on it is a lit one
    /// that is black for every light and glows with its texture: it looks the same as the unlit one.
    private func objectSurface(tint: Float = 1, texture: TextureResource) -> any Material {
        guard shadowShare > 0 else {
            var material = UnlitMaterial()
            material.color = .init(tint: UIColor(white: CGFloat(tint), alpha: 1), texture: .init(texture))
            return material
        }
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: .black)
        material.emissiveColor = .init(color: .black, texture: .init(texture))
        material.emissiveIntensity = SunLight.linear(tint)
        material.roughness = .init(floatLiteral: 1)
        material.metallic = .init(floatLiteral: 0)
        material.specular = .init(floatLiteral: 0)
        return material
    }

    private static func seenFromBothSides(_ material: any Material) -> any Material {
        if var plain = material as? UnlitMaterial { plain.faceCulling = .none; return plain }
        if var lit = material as? PhysicallyBasedMaterial { lit.faceCulling = .none; return lit }
        if var graph = material as? ShaderGraphMaterial { graph.faceCulling = .none; return graph }          // (with soft shadows)
        return material
    }

    /// With shadows on, the colour table has two rows: things as they are (the glow alone: turning blades), and things in the sun, which show
    /// shadows like the ground does (`descriptor(receives:)`).
    private func objectTableMaterial(_ environment: LiveEnvironment) -> (any Material)? {
        guard shadowShare > 0 else { return nil }
        let table = ObjectPalette.shadowTable(colourTable(environment), share: surfacesLit ? 1 : shadowShare)
        guard let glow = try? makeTexture(rgba: table.glow, width: ObjectPalette.count, height: 2, mipmaps: false),
              let sunlit = try? makeTexture(rgba: table.sunlit, width: ObjectPalette.count, height: 2, mipmaps: false) else { return nil }
        if let soft = sunlitMaterial(base: sunlit, light: 1, glow: glow, glowLight: 1) { return soft }
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: .white, texture: .init(sunlit))
        material.emissiveColor = .init(color: .black, texture: .init(glow))
        material.emissiveIntensity = 1
        material.roughness = .init(floatLiteral: surfacesLit ? 0.8 : 1)
        material.metallic = .init(floatLiteral: 0)
        material.specular = .init(floatLiteral: surfacesLit ? 0.08 : 0)
        if surfacesLit, finish.contains(.roughness) {
            // (A value for each colour, like the colours themselves.)
            func table(_ value: KeyPath<SurfaceMaterial, Float>) -> MaterialParameters.Texture? {
                (try? makeTexture(rgba: MaterialTable.pixels(value, season: environment.season), width: ObjectPalette.count, height: 2, mipmaps: false, isData: true)).map { .init($0) }
            }
            if let rough = table(\.roughness), let metal = table(\.metalness), let specular = table(\.specular) {
                material.roughness = .init(scale: 1, texture: rough)
                material.metallic = .init(scale: 1, texture: metal)
                material.specular = .init(scale: 1, texture: specular)
            }
        }
        return material
    }

    // MARK: Soft shadows

    /// Whether the soft shadows are used, from the switch, the weather and the hour. Without the detail materials, which read them, the old shadow maps stay.
    private func prepareSoftShadows(_ environment: LiveEnvironment) {
        let settings = model.settings
        softShadows = settings.render.contains(.softshadows) && shadowShare > 0 && settings.groundDetail && settings.roadDetail && settings.treeDetail
        guard softShadows else { return softMap = nil }
        if softMap == nil { softMap = SoftShadowMap() }
        guard let softMap, softMap.problem == nil, softProblem == nil else { return softShadows = false }
        softMap.reset(sun: environment.sunDirection)
        if !hasSunlitGraph() { sunlitMissed = true }
    }

    /// The material of the houses with soft shadows is loaded once, before the scene is built for them.
    private func hasSunlitGraph() -> Bool {
        guard sunlitGraph == nil, softProblem == nil else { return true }
        guard !sunlitLoading else { return false }
        sunlitLoading = true
        Task {
            do { sunlitGraph = try await ShaderGraphMaterial(named: SunlitGraph.materialPath, from: Data(SunlitGraph.usda().utf8)) } catch { softProblem = String(describing: error) }
            sunlitLoading = false
            // (A scene that could not wait has houses without soft shadows.)
            if sunlitMissed { rebuildAll() }
            sunlitMissed = false
        }
        return false
    }

    /// Streets that are built before their material is there would keep a plain one, on which no soft shadow falls (not for long: it may never come).
    private var waitsForRoads: Bool { softShadows && roadLoadingSince.map { Date().timeIntervalSince($0) < 4 } ?? false }

    private func setSoftShadows(on material: inout ShaderGraphMaterial) throws {
        guard softShadows, let softMap, let environment else { return }
        let frame = ShadowRules.Frame(sun: environment.sunDirection)
        func set(_ input: ShadowRules.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
        try set(.softMap, .textureResource(softMap.texture))
        try set(.softAcross, .simd3Float(frame.across))
        try set(.softAlong, .simd3Float(frame.along))
        try set(.softSun, .simd3Float(frame.sun))
        try set(.softSpread, .float(ShadowRules.spread(sky: environment.sky)))
        try set(.softWind, .float(model.settings.weather.grassSway))
        try set(.softDepth, .float(surfacesLit ? shadowShare : 1))
    }

    /// A lit material with a glow of its own that shows the soft shadows; `nil` without them.
    private func sunlitMaterial(base: TextureResource, light: Float, glow: TextureResource, glowLight: Float) -> (any Material)? {
        guard softShadows, !surfacesLit, var material = sunlitGraph else { return nil }
        func set(_ input: SunlitGraph.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
        do {
            try set(.base, .textureResource(base))
            try set(.light, .float(light))
            try set(.glow, .textureResource(glow))
            try set(.glowLight, .float(glowLight))
            try setSoftShadows(on: &material)
            return material
        } catch {
            softProblem = String(describing: error)
            return nil
        }
    }

    /// Something that stands still throws a soft shadow and leaves the shadow maps of RealityKit.
    private func castSoftly(_ entity: Entity, _ mesh: MeshData, isRigid: Bool = true) {
        guard softShadows, let softMap else { return }
        entity.components.set(DynamicLightShadowComponent(castsShadow: false))
        softMap.add(mesh, owner: entity, isRigid: isRigid)
    }

    /// Prepares the entity of a ground surface for the sun with shadows: it takes light from the sun only and casts no shadow itself
    /// (the shadows of the mountains are in the ground texture).
    private func receiveShadows(_ entity: ModelEntity) {
        guard shadowShare > 0 else { return }
        entity.components.set(ImageBasedLightReceiverComponent(imageBasedLight: noEnvironment))
        entity.components.set(DynamicLightShadowComponent(castsShadow: false))
    }

    /// Colour tables for the distance bands of fog. Without fog every band uses the normal material.
    private func buildHazeMaterials(_ environment: LiveEnvironment, base: UnlitMaterial) {
        hazeAmounts = environment.sky.objectHazeAmounts()
        hazeColour = SkyBaker.horizonColor(sunElevation: environment.sunElevation, sky: environment.sky)
        roadMaterials = [:]
        wallMaterials = [:]
        hazeObjectMaterials = []
        plantMaterials = [:]
        guard environment.sky.hasObjectHaze else { return }
        let palette = colourTable(environment)
        for amount in hazeAmounts {
            guard let texture = try? makeTexture(rgba: HazeTint.apply(rgba: palette, colour: hazeColour, amount: amount),
                                                 width: ObjectPalette.count, height: ObjectPalette.shadeRows, mipmaps: false) else {
                hazeObjectMaterials.append(base)
                continue
            }
            var material = base
            material.color = .init(tint: .white, texture: .init(texture))
            hazeObjectMaterials.append(material)
        }
    }

    /// Loads the mirror material; what is drawn already is built again with it.
    private func loadMirror() {
        guard mirror == nil, !mirrorLoading, mirrorProblem == nil else { return }
        mirrorLoading = true
        Task {
            do { mirror = try await ShaderGraphMaterial(named: ReflectionGraph.materialPath, from: Data(ReflectionGraph.usda().utf8)) } catch {
                mirrorProblem = String(describing: error)
            }
            mirrorLoading = false
            if mirror != nil, hasMirror { rebuildAll() }
        }
    }

    /// The mirror material over a texture for a fog band; `nil` when it is switched off or cannot be used.
    private func mirrorMaterial(_ look: ReflectionGraph.Look, base: TextureResource, light: Float, band: Int) -> (any Material)? {
        guard hasMirror, var material = mirror, let mirrorSky, let environment else { return nil }
        let isFeature = model.settings.render.contains(.mirror), isWater = look == .water
        // (Ice does not mirror like water.)
        if isFeature, isWater, !WaterMirror.isOpen(season: environment.season) { return nil }
        let ripple = isFeature && isWater ? WaterMirror.ripple(cloudCover: environment.sky.cloudCover, precipitation: model.settings.weather.precipitation, isStorm: model.settings.weather.hasLightning) : look.ripple
        let fogged = environment.sky.hasObjectHaze && band < hazeAmounts.count
        func set(_ input: ReflectionGraph.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
        do {
            try set(.base, .textureResource(base))
            try set(.sky, .textureResource(mirrorSky.sky))
            try set(.clouds, .textureResource(mirrorSky.clouds ?? mirrorSky.sky))
            try set(.cloudShare, .float(mirrorSky.clouds == nil ? 0 : 1))
            try set(.cloudTurn, .float(Float(cloudAngle / (2 * .pi))))
            try set(.tint, .float(look.tint * light))
            try set(.strength, .float(look.strength))
            try set(.ripple, .float(ripple))
            try set(.land, .textureResource(mirrorSky.sky))          // (until there is one)
            try set(.rippleScale, .float(look.rippleScale))
            try set(.puddles, .float(look.puddles))
            try set(.haze, .float(fogged ? hazeAmounts[band] : 0))
            try set(.hazeColour, .color(CGColor(srgbRed: CGFloat(hazeColour.x), green: CGFloat(hazeColour.y), blue: CGFloat(hazeColour.z), alpha: 1)))
        } catch {
            mirrorProblem = String(describing: error)
            return nil
        }
        return material
    }

    /// The land on its head in the nearest lake. Not on ice, and not in thick fog, where there is no land to be seen.
    private func updateMirror(dt: Double) {
        guard model.settings.render.contains(.mirror), mirror != nil, mirrorProblem == nil, isShown, let environment, let skyNormalMaterial,
              WaterMirror.isOpen(season: environment.season), environment.sky.fog < 0.6 else {
            landMirror = nil
            return
        }
        if landMirror == nil, !landMirrorMaking {
            landMirrorMaking = true
            Task {
                do {
                    landMirror = try MirrorRender()
                    landMirror?.onWork = { [weak self] in self?.workDone.append(("land in the water", $0)) }
                } catch { mirrorProblem = String(describing: error) }
                landMirrorMaking = false
            }
        }
        let clouds = cloudSky.isEnabled ? cloudNormalMaterial : nil
        landMirror?.step(.init(camera: camera, fieldOfView: camera.camera.fieldOfViewInDegrees, lakes: { [self] in ringLakes.keys.sorted().flatMap { ringLakes[$0] ?? [] } },
                               ground: terrainRoot, scenery: sceneryRoot,
                               left: { [self] in Set((Array(waterEntities.values) + Array(streamEntities.values)).map { ObjectIdentifier($0) } + grassPieces.values.compactMap(\.entity).map { ObjectIdentifier($0) }) },
                               skies: [(sky, skyNormalMaterial)] + (clouds.map { [(cloudSky, $0)] } ?? []), sun: shadowShare > 0 ? sun : nil, skyLight: surfacesLit ? skyLight : nil, water: Array(waterEntities.values)), dt: dt)
    }

    /// Water for a fog band: with the sky in it, or the plain colour of the table.
    private func waterMaterial(band: Int) -> (any Material)? {
        if let cached = waterMaterials[band] {
            // (The newest picture of the land: a lake that changes its band would show none for a moment.)
            guard let landMirror, var material = cached as? ShaderGraphMaterial else { return cached }
            landMirror.put(on: &material)
            return material
        }
        let plain = environment?.sky.hasObjectHaze == true && band < hazeObjectMaterials.count ? hazeObjectMaterials[band] : objectMaterial
        let material = mirrorColours.flatMap { mirrorMaterial(.water, base: $0, light: 1, band: band) } ?? plain
        waterMaterials[band] = material
        return material
    }

    /// Running water for a fog band; with the reflections on, the sky in its streaks (they stand still then, the ripples of the mirror move).
    private func streamMaterial(band: Int, prepared: TextureResource? = nil) -> (any Material)? {
        guard let environment else { return nil }
        let isFogged = environment.sky.hasObjectHaze && band < hazeAmounts.count, key = isFogged ? band : 0
        if let cached = streamMaterials[key] { return cached }
        let light = SunLight.unlitFactor(elevation: environment.sunElevation)
        var material: (any Material)?
        if hasMirror, let plain = prepared ?? texture(streamPicture(band: band, isPlain: true)) { material = mirrorMaterial(.water, base: plain, light: SunLight.linear(light), band: key) }
        if material == nil, let texture = (hasMirror ? nil : prepared) ?? texture(streamPicture(band: band, isPlain: false)) {
            material = groundMaterial(tint: light, texture: .init(texture))
        }
        streamMaterials[key] = material
        return material
    }

    /// `isPlain`: without the fog (the material that mirrors has its own).
    private func streamPicture(band: Int, isPlain: Bool) -> Picture {
        let season = environment?.season ?? .summer, colour = hazeColour
        let amount = !isPlain && environment?.sky.hasObjectHaze == true && band < hazeAmounts.count ? hazeAmounts[band] : 0
        return Picture(width: StreamTexture.width, height: StreamTexture.height) { HazeTint.apply(rgba: StreamTexture.bake(season: season), colour: colour, amount: amount) }
    }

    /// A picture that can be worked out on any thread.
    private struct Picture: Sendable {
        var width: Int, height: Int, alpha = false
        var bake: @Sendable () -> [UInt8]
    }

    private func texture(_ picture: Picture) -> TextureResource? {
        try? makeTexture(rgba: picture.bake(), width: picture.width, height: picture.height, mipmaps: true, alpha: picture.alpha)
    }

    /// Makes the materials of streets, walls and streams that a job is about to need, one after the other: their pictures on another thread. On the spot they
    /// took up to 12 ms each. (What is still missing then is made there.)
    private func prepare(roads: Set<RoadLook> = [], walls: [Int] = [], streams: Bool = false, priority: TaskPriority = .utility) async {
        let isFogged = environment?.sky.hasObjectHaze == true && !hazeAmounts.isEmpty
        func load(_ picture: Picture) async -> TextureResource? {
            let serial = lookSerial, pixels = await Task.detached(priority: priority, operation: picture.bake).value
            let made = try? await loadTexture(rgba: pixels, width: picture.width, height: picture.height, mipmaps: true, alpha: picture.alpha)
            return serial == lookSerial ? made : nil
        }
        // (In fog each distance has its own.)
        for band in isFogged ? Array(hazeAmounts.indices) : [0] {
            for look in roads where roadMaterials[RoadKey(look: look, band: band)] == nil {
                if let made = await load(roadPicture(look, band: band, isPlain: roadIsWetMirror(look))) { _ = roadMaterial(look, band: band, prepared: made) }
            }
            for index in walls where wallMaterials[band * 100 + index] == nil {
                if let made = await load(wallPicture(index, band: band)) { _ = wallMaterial(index, band: band, prepared: made) }
            }
            if streams, streamMaterials[band] == nil, let made = await load(streamPicture(band: band, isPlain: hasMirror)) { _ = streamMaterial(band: band, prepared: made) }
        }
    }

    /// The relief that a wall colour shows (not under the snow of a roof).
    private func relief(ofWall index: Int) -> WallRelief.Baked? {
        model.settings.render.contains(.normals) && !(WallPattern.pattern(forPalette: index).isRoof && environment?.season == .winter) ? wallRelief : nil
    }

    private func wallPicture(_ index: Int, band: Int) -> Picture {
        // With a relief: its normals where the sun and the sky light the walls, else colours with the light from above in them.
        let relief = relief(ofWall: index), coloured = (surfacesLit ? relief?.colours : relief?.shaded)?[index], season = environment?.season ?? .summer
        let size = coloured == nil ? WallTexture.size(palette: index) : WallRelief.colourSize, snow = SettlingSnow.share(palette: index) * SettlingSnow.amount(step: snowStep)
        let colour = hazeColour, amount = environment?.sky.hasObjectHaze == true && band < hazeAmounts.count ? hazeAmounts[band] : 0
        // (Roofs have snow in winter, walls look the same all year.)
        return Picture(width: size, height: size) {
            let pixels = HazeTint.apply(rgba: coloured ?? WallTexture.bake(palette: index, size: size, season: season), colour: SettlingSnow.colour(light: 1), amount: snow)
            return HazeTint.apply(rgba: pixels, colour: colour, amount: amount)
        }
    }

    /// Lets the rivers and streams run (not in winter: they are frozen).
    private func updateStreams(dt: Double) {
        guard !streamEntities.isEmpty, let environment, environment.season != .winter, isShown else { return }
        streamClock += dt
        let flow = MaterialParameterTypes.TextureCoordinateTransform(offset: SIMD2(0, StreamTexture.offset(seconds: streamClock)))
        for entity in streamEntities.values {
            guard let material = entity.model?.materials.first else { continue }
            if var plain = material as? UnlitMaterial {
                plain.textureCoordinateTransform = flow
                entity.model?.materials = [plain]
            } else if var lit = material as? PhysicallyBasedMaterial {
                lit.textureCoordinateTransform = flow
                entity.model?.materials = [lit]
            }
        }
    }

    /// The material of the ride's way for a fog band. Paths have ragged edges: the transparent part of the texture is cut out (no blending, so
    /// that nothing has to be sorted).
    private func roadMaterial(_ look: RoadLook, band: Int, prepared: TextureResource? = nil) -> (any Material)? {
        guard let environment else { return nil }
        let fogged = environment.sky.hasObjectHaze && !hazeAmounts.isEmpty
        let key = RoadKey(look: look, band: fogged ? min(band, hazeAmounts.count - 1) : 0)
        if let cached = roadMaterials[key] { return cached }
        let isMirror = roadIsWetMirror(look)
        if isMirror, let texture = prepared ?? texture(roadPicture(look, band: key.band, isPlain: true)),
           let material = mirrorMaterial(.wetRoad, base: texture, light: SunLight.linear(SunLight.unlitFactor(elevation: environment.sunElevation)), band: key.band) {
            roadMaterials[key] = material
            return material
        }
        let ragged = look.surface.isNatural
        guard let texture = (isMirror ? nil : prepared) ?? texture(roadPicture(look, band: key.band, isPlain: false)) else { return nil }
        if let detailed = detailedRoad(look, texture, band: key.band) {
            roadMaterials[key] = detailed
            return detailed
        }
        var material = groundMaterial(tint: SunLight.unlitFactor(elevation: environment.sunElevation), texture: .init(texture))
        if ragged, var plain = material as? UnlitMaterial {
            plain.blending = .transparent(opacity: .init(floatLiteral: 1))          // (the alpha comes with the colour)
            plain.opacityThreshold = 0.5
            material = plain
        } else if ragged, var lit = material as? PhysicallyBasedMaterial {
            lit.blending = .transparent(opacity: .init(floatLiteral: 1))          // (the alpha comes with the colour)
            lit.opacityThreshold = 0.5
            material = lit
        }
        roadMaterials[key] = material
        return material
    }

    /// A wet road that mirrors the sky by a material of its own.
    private func roadIsWetMirror(_ look: RoadLook) -> Bool {
        model.settings.weather.precipitation == .rain && !look.surface.isNatural && !(roadMirrors && model.settings.roadDetail)
    }

    /// `isPlain`: without the fog (the material that mirrors has its own).
    private func roadPicture(_ look: RoadLook, band: Int, isPlain: Bool) -> Picture {
        // Wet in rain, whitened in snowfall.
        let precipitation = model.settings.weather.precipitation, season = environment?.season ?? .summer, colour = hazeColour
        var wet = precipitation.roadTint
        if snowSettles { wet.amount = SettlingSnow.road(amount: SettlingSnow.amount(step: snowStep)) }
        let amount = !isPlain && environment?.sky.hasObjectHaze == true && band < hazeAmounts.count ? hazeAmounts[band] : 0
        let isFine = look.surface == .asphalt && model.settings.roadDetail
        let width = look.isStreets ? StreetTexture.width : (isFine ? 512 : 128), height = look.isStreets ? StreetTexture.height : (look.surface.isPath || isFine ? 512 : 256)
        return Picture(width: width, height: height, alpha: !isPlain && look.surface.isNatural) { [wet] in
            let pixels = look.isStreets ? StreetTexture.pixels
                : RoadTextureBaker.bake(surface: look.surface, width: width, height: height, snowy: look.snowy, season: season, wet: precipitation == .rain)
            return HazeTint.apply(rgba: HazeTint.apply(rgba: pixels, colour: wet.colour, amount: wet.amount), colour: colour, amount: amount)
        }
    }

    /// The material of a textured wall colour for a fog band (made on demand: the texture is baked on the CPU, tinted by the fog like the road).
    private func wallMaterial(_ index: Int, band: Int, prepared: TextureResource? = nil) -> (any Material)? {
        guard let environment else { return nil }
        let fogged = environment.sky.hasObjectHaze && !hazeAmounts.isEmpty
        let band = fogged ? min(band, hazeAmounts.count - 1) : 0
        let key = band * 100 + index
        if let cached = wallMaterials[key] { return cached }
        guard let texture = prepared ?? texture(wallPicture(index, band: band)) else { return nil }
        let pattern = WallPattern.pattern(forPalette: index), hasRelief = relief(ofWall: index) != nil
        let light = SunLight.linear(SunLight.unlitFactor(elevation: environment.sunElevation))
        var material = sunlitMaterial(base: texture, light: light, glow: texture, glowLight: light * (1 - shadowShare))
            ?? groundMaterial(tint: SunLight.unlitFactor(elevation: environment.sunElevation), texture: .init(texture), lit: surfacesLit)
        if surfacesLit, var lit = material as? PhysicallyBasedMaterial {
            if finish.contains(.roughness) {
                let values = MaterialTable.wall(pattern, snowy: environment.season == .winter)
                lit.roughness = .init(floatLiteral: values.roughness)
                lit.metallic = .init(floatLiteral: values.metalness)
                lit.specular = .init(floatLiteral: values.specular)
            }
            if hasRelief, let map = wallReliefMaps[pattern] { lit.normal = .init(texture: .init(map)) }
            material = lit
        }
        wallMaterials[key] = material
        return material
    }

    private func registerHaze(_ entity: ModelEntity, kind: HazeKind) {
        if roadLoadingSince != nil, case .road(let look) = kind { plainRoads.append((entity, look)) }
        if shadowShare > 0 {
            var takesSky = surfacesLit
            if case .road = kind { takesSky = false }
            entity.components.set(ImageBasedLightReceiverComponent(imageBasedLight: takesSky ? skyLight : noEnvironment))
        }
        guard environment?.sky.hasObjectHaze == true else { return }
        var target = HazeTarget(entity: entity, kind: kind)
        applyHaze(&target)
        hazeTargets[ObjectIdentifier(entity)] = target
    }

    /// Horizontal distance from the rider to the nearest point of an entity's bounds.
    private func distanceToRider(_ entity: ModelEntity) -> Double {
        let bounds = entity.visualBounds(relativeTo: sceneryRoot)
        let p = rider.position(relativeTo: sceneryRoot)
        let dx = max(bounds.min.x - p.x, 0, p.x - bounds.max.x)
        let dz = max(bounds.min.z - p.z, 0, p.z - bounds.max.z)
        return Double((dx * dx + dz * dz).squareRoot())
    }

    private func applyHaze(_ target: inout HazeTarget) {
        let band = SkyConditions.hazeBand(distance: distanceToRider(target.entity))
        guard band != target.band else { return }
        target.band = band
        switch target.kind {
        case .palette:
            if band < hazeObjectMaterials.count { target.entity.model?.materials = [hazeObjectMaterials[band]] }
        case .plants:
            if let material = plantMaterial(band: band) { target.entity.model?.materials = [material] }
        case .water:
            if let material = waterMaterial(band: band) { target.entity.model?.materials = [material] }
        case .stream:
            if let material = streamMaterial(band: band) { target.entity.model?.materials = [material] }
        case .road(let look):
            if let material = roadMaterial(look, band: band) { target.entity.model?.materials = [material] }
        case .wall(let index):
            if let material = wallMaterial(index, band: band) { target.entity.model?.materials = [material] }
        }
    }

    /// Moves scenery that the rider has come closer to (or left behind) into the matching fog band.
    private func updateHaze() {
        guard environment?.sky.hasObjectHaze == true else {
            hazeTargets = [:]
            return
        }
        for key in Array(hazeTargets.keys) {
            guard var target = hazeTargets[key] else { continue }
            if target.entity.parent == nil { hazeTargets[key] = nil; continue }
            applyHaze(&target)
            hazeTargets[key] = target
        }
    }

    private func configurePrecipitation(_ kind: PrecipitationKind) {
        precipitationKind = kind
        sound.setRain(kind == .rain)
        for tile in precipitationTiles { tile.removeFromParent() }
        precipitationTiles = []
        guard kind != .none,
              let resource = try? MeshResource.generate(from: [descriptor(PrecipitationMesh.build(kind: kind), name: "precipitation")]) else { return }
        var material = UnlitMaterial()
        let c = kind.colour
        material.color = .init(tint: UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1))
        material.blending = .transparent(opacity: .init(floatLiteral: kind.opacity))
        material.faceCulling = .none
        for _ in 0..<12 {
            let tile = ModelEntity(mesh: resource, materials: [material])
            precipitationRoot.addChild(tile)
            precipitationTiles.append(tile)
        }
    }

    private func configureStorm(on: Bool) {
        stormOn = on
        stormClock = 0
        nextStrike = 0
        pendingThunder = []
        lastFlash = 0
        model.flash = 0
        boltStrike = -1
        bolt.isEnabled = false
        if skyFlashing {
            sky.model?.materials = skyNormalMaterial.map { [$0] } ?? []
            cloudSky.model?.materials = cloudNormalMaterial.map { [$0] } ?? []
        }
        skyFlashing = false
    }

    /// Lightning: the flash lights the sky, the sun light and (as a white veil on the screen) everything; the thunder follows after the
    /// distance of the strike divided by the speed of sound.
    private func updateStorm(dt: Double) {
        guard stormOn else { return }
        stormClock += dt
        let flash = Thunderstorm.flash(at: stormClock)
        if abs(flash - lastFlash) > 0.01 || (flash == 0 && lastFlash != 0) {
            lastFlash = flash
            model.flash = Double(flash)
            sun.light.intensity = currentSunIntensity(flash: flash)
            let shouldFlash = flash > 0.25
            if shouldFlash != skyFlashing, let skyFlashMaterial, let skyNormalMaterial {
                skyFlashing = shouldFlash
                sky.model?.materials = [shouldFlash ? skyFlashMaterial : skyNormalMaterial]
                if let cloudFlashMaterial, let cloudNormalMaterial { cloudSky.model?.materials = [shouldFlash ? cloudFlashMaterial : cloudNormalMaterial] }
            }
        }
        updateBolt(flash: flash)
        while true {
            let strike = Thunderstorm.strike(index: nextStrike)
            guard strike.time <= stormClock else { break }
            pendingThunder.append((strike.time + strike.thunderDelay, strike.distance))
            nextStrike += 1
        }
        while let due = pendingThunder.first(where: { $0.time <= stormClock }) {
            pendingThunder.removeAll { $0.time == due.time }
            let distance = due.distance
            Task.detached(priority: .utility) {
                let samples = Thunderstorm.thunder(distance: distance)
                await self.sound.play(samples)
            }
        }
    }

    /// The bolt of the strike that is flashing: a jagged ribbon from 1.8 km up to the ground, standing where the strike hit (the distance of
    /// the strike, at its bearing from where the rider was looking when it began) and turned towards the camera. Shown while the flash is on.
    private func updateBolt(flash: Float) {
        let around = Int((stormClock - Thunderstorm.firstStrike) / Thunderstorm.spacing)
        var active = -1
        for index in max(around - 1, 0)...max(around + 1, 0) {
            let strike = Thunderstorm.strike(index: index)
            if stormClock >= strike.time && stormClock < strike.time + 1.5 { active = index }
        }
        guard active >= 0, flash > 0.15 else {
            bolt.isEnabled = false
            return
        }
        if active != boltStrike {
            boltStrike = active
            let strike = Thunderstorm.strike(index: active)
            let cameraPosition = camera.position(relativeTo: root)
            let forward = camera.convert(direction: SIMD3<Float>(0, 0, -1), to: root)
            let heading = atan2(Double(forward.x), Double(-forward.z))             // 0 = north
            let angle = heading + strike.bearing
            let distance = min(max(strike.distance, 1200), 6000)
            let base = SIMD3<Float>(cameraPosition.x + Float(sin(angle) * distance), cameraPosition.y - 40, cameraPosition.z - Float(cos(angle) * distance))
            let mesh = LightningBolt.build(seed: UInt64(active) &+ 101, height: 1900, width: Float(distance) * 0.006 + 4)
            guard let resource = try? MeshResource.generate(from: [descriptor(mesh, name: "bolt")]) else { return }
            var material = UnlitMaterial()
            material.color = .init(tint: UIColor(red: 0.92, green: 0.95, blue: 1, alpha: 1))
            material.faceCulling = .none
            bolt.model = ModelComponent(mesh: resource, materials: [material])
            bolt.look(at: SIMD3<Float>(cameraPosition.x, base.y, cameraPosition.z), from: base, relativeTo: nil)
        }
        bolt.isEnabled = true
    }

    /// The clouds drift: the cloud dome turns slowly about the vertical axis (about 0.03 degrees a second, 50 degrees in half an hour;
    /// faster in a storm). The sun is part of the other dome, so it stays where it is.
    private func updateClouds(dt: Double) {
        guard cloudSky.isEnabled else { return }
        let speed = model.settings.weather.hasLightning ? 0.0012 : 0.0005
        cloudAngle = (cloudAngle + dt * speed).truncatingRemainder(dividingBy: 2 * .pi)
        cloudSky.orientation = simd_quatf(angle: Float(cloudAngle), axis: SIMD3<Float>(0, 1, 0))
        if cloudGraph != nil, abs(cloudAngle - cloudSunAngle) > 0.02, model.settings.cloudDetail, let environment { drawClouds(environment) }
    }

    /// Gives the cloud dome its drawn clouds, as soon as their material is loaded.
    private func drawClouds(_ environment: LiveEnvironment) {
        guard let cloudGraph, let cloudPattern else { return loadCloudGraph() }
        guard cloudProblem == nil else { return }
        let look = CloudLook(environment: environment)
        // The dome turns with the wind, the sun does not.
        cloudSunAngle = cloudAngle
        let sun = simd_quatf(angle: Float(-cloudAngle), axis: SIMD3<Float>(0, 1, 0)).act(look.sun)
        func material(flash: Float) throws -> ShaderGraphMaterial {
            var material = cloudGraph
            func set(_ input: CloudGraph.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
            try set(.pattern, .textureResource(cloudPattern))
            try set(.limit, .float(look.limit))
            try set(.thick, .float(look.thick))
            try set(.lit, .simd3Float(look.lit))
            try set(.shade, .simd3Float(look.shade))
            try set(.rim, .simd3Float(look.rim))
            try set(.sun, .simd3Float(sun))
            try set(.flash, .float(flash))
            return material
        }
        do {
            let normal = try material(flash: 0), lightning = try material(flash: 0.8)
            cloudNormalMaterial = normal
            cloudFlashMaterial = lightning
            cloudSky.model?.materials = [skyFlashing ? lightning : normal]
        } catch { cloudProblem = String(describing: error) }
    }

    private func loadCloudGraph() {
        guard cloudGraph == nil, !cloudLoading, cloudProblem == nil else { return }
        cloudLoading = true
        Task {
            do {
                let pixels = await Task.detached { CloudDetail.pattern }.value
                let graph = try await ShaderGraphMaterial(named: CloudGraph.materialPath, from: Data(CloudGraph.usda().utf8))
                cloudPattern = try makeTexture(rgba: pixels, width: CloudDetail.size, height: CloudDetail.size, mipmaps: true, isData: true)
                cloudGraph = graph
            } catch { cloudProblem = String(describing: error) }
            cloudLoading = false
            if let environment, cloudSky.isEnabled, model.settings.cloudDetail { drawClouds(environment) }
        }
    }

    /// Tells the picture effects where the sun is and how far one can see.
    private func updatePicture(dt: Double) {
        guard model.pictureEffects, let environment else { return }
        var params = PictureShader.Params()
        let toSun = camera.orientation(relativeTo: nil).inverse.act(environment.sunDirection)
        let weather = model.settings.weather.precipitation
        let rays = PictureShader.Params.rays(sunElevation: environment.sunElevation, visibility: environment.sky.sunVisibility, towardSun: -toSun.z, isDry: weather == .none,
                                             mist: ValleyMist.strength(sunElevation: environment.sunElevation, sunAzimuth: environment.sunAzimuth, sky: environment.sky, precipitation: weather))
        params.sun = SIMD4(toSun, rays * Float(1 - tunnelDark))
        params.sunColour = SIMD4(simd_mix(SunLight.color(elevation: environment.sunElevation), SIMD3(repeating: 1), SIMD3(repeating: 0.05)), 0)
        if rays > 0, model.picture.contains(.rays), let sampler {
            var air = airAround.air(eye: SIMD3<Double>(camera.position(relativeTo: root)), sun: SIMD3<Double>(environment.sunDirection), dt: dt, tiles: tilesArrived) { sampler.height(east: $0, north: $1) }
            air.up = camera.orientation(relativeTo: nil).inverse.act(SIMD3(0, 1, 0))
            air.clouds = SunRays.clouds(environment.sky)
            params.setAir(air)
        }
        if model.picture.contains(.contact) {
            // The short shadows need the sun: a mountain in front of it takes them away (looked up now and then, and never at once).
            contactSun.check -= dt
            if contactSun.check <= 0, let sampler {
                contactSun.check = 0.4
                contactSun.wanted = SunGlare.open(eye: SIMD3<Double>(camera.position(relativeTo: root)), direction: SIMD3<Double>(environment.sunDirection),
                                                  heightAt: { sampler.height(east: $0, north: $1) }, isWood: { _, _ in false })
            }
            contactSun.open += (contactSun.wanted - contactSun.open) * Float(min(dt * 3, 1))
            params.contact.y = ContactShadows.sun(environment: environment, hasShadowMaps: shadowShare > 0, tunnelDark: tunnelDark, open: contactSun.open)
        } else { params.contact.x = 0 }
        params.rays.x = model.picture.contains(.rays) ? 1 : 0
        picture.features = model.picture.subtracting(probe?.off ?? [])
        // Fog covers the shadows of things further away.
        params.look.y = Float(160 - 110 * environment.sky.fog)
        let look = GradingLook.step(from: gradingLook, to: GradingLook(environment: environment, inTunnel: tunnelDark), dt: dt)
        gradingLook = look
        params.setGrading(look)
        if model.picture.contains(.blur), !UIAccessibility.isReduceMotionEnabled {
            params.before = cameraMovement.before
            let view = camera.orientation(relativeTo: nil), turn = rider.orientation.inverse * view, q = turn.real < 0 ? -turn.imag : turn.imag
            params.blur = SIMD4(cameraMovement.limit, q.x, q.y, q.z)
            // (Without the figure it is the handlebar or the arms, close around the camera.)
            params.rider = model.cameraMode.showsRider
                ? SIMD4(view.inverse.act(rider.position - camera.position(relativeTo: nil)), model.sport == .running ? 0.2 : 0.05) : SIMD4(0, 0, 0, -1.15)
        }
        picture.params = params
    }

    /// Turns the blades of wind turbines and windmills (a few entities at most, so every frame is fine); the angle is reduced to one turn so that it stays exact.
    private func updateRotors(dt: Double) {
        guard !detailRotors.isEmpty else { return }
        rotorClock += dt
        for rotors in detailRotors.values {
            for rotor in rotors where rotor.entity.parent != nil {
                let angle = Float((Double(rotor.radiansPerSecond) * rotorClock).truncatingRemainder(dividingBy: 2 * .pi))
                rotor.entity.orientation = simd_quatf(angle: angle, axis: rotor.axis)
            }
        }
    }

    /// Makes the cabins and chairs of the lifts that are new and takes away those whose detail pieces are gone.
    private func assembleLifts() {
        var kept: [DrawnLift] = []
        for line in detailLifts.sorted(by: { $0.key < $1.key }).flatMap(\.value) where !kept.contains(where: { $0.line.isSameLift(as: line) }) {
            if let index = drawnLifts.firstIndex(where: { $0.line == line }) {
                kept.append(drawnLifts.remove(at: index))
                continue
            }
            kept.append(DrawnLift(line: line, carriers: []))
        }
        for lift in drawnLifts { for entity in lift.carriers { entity.removeFromParent() } }
        drawnLifts = kept
        chunkTriangles[Self.liftTriangles] = kept.isEmpty ? nil : kept.reduce(0) { $0 + $1.line.count * LiftLine.mesh($1.line.carrier).triangleCount }
        updateLifts(dt: 0)
    }

    /// Hangs up the cabins and chairs of new lifts, a few in each frame: all 60 of a long one at once took up to 10 ms.
    private func hangCarriers() {
        guard let objectMaterial, let n = drawnLifts.firstIndex(where: { $0.carriers.count < $0.line.count }) else { return }
        let line = drawnLifts[n].line
        if liftMeshes[line.carrier] == nil {
            liftMeshes[line.carrier] = try? MeshResource.generate(from: [descriptor(LiftLine.mesh(line.carrier), name: "lift carrier", shaded: true)])
        }
        guard let mesh = liftMeshes[line.carrier] else { return }
        for _ in 0..<min(6, line.count - drawnLifts[n].carriers.count) {
            let entity = ModelEntity(mesh: mesh, materials: [objectMaterial])
            sceneryRoot.addChild(entity)
            registerHaze(entity, kind: .palette)
            drawnLifts[n].carriers.append(entity)
        }
    }

    /// The cabins and chairs move along their cables (also while the ride is paused, like the blades of the turbines).
    private func updateLifts(dt: Double) {
        guard !drawnLifts.isEmpty else { return }
        liftClock += dt
        hangCarriers()
        for lift in drawnLifts {
            for (index, entity) in lift.carriers.enumerated() {
                let place = lift.line.place(index, at: liftClock)
                entity.position = place.position
                entity.orientation = simd_quatf(angle: place.yaw, axis: [0, 1, 0])
                if entity.isEnabled != place.isFree { entity.isEnabled = place.isFree }
            }
        }
    }

    private func updatePrecipitation(dt: Double) {
        guard precipitationKind != .none, !precipitationTiles.isEmpty else { return }
        if precipitationKind == .rain, isShown { sound.setRain(true) }       // (leaving the tab had stopped it)
        precipitationClock += dt
        let origins = PrecipitationMesh.tileOrigins(camera: camera.position(relativeTo: root), time: precipitationClock,
                                                    fallSpeed: precipitationKind.fallSpeed, sway: precipitationKind.sway)
        for (tile, origin) in zip(precipitationTiles, origins) { tile.position = origin }
    }

    private func updateRiderModel() {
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

    /// The light of the sun: dimmed to a tenth inside a tunnel, plus the flash of lightning.
    private func currentSunIntensity(flash: Float) -> Float {
        guard shadowShare == 0 else { return Self.shadowSunLux * shadowShare }
        return sunBaseIntensity * Float(1 - 0.9 * tunnelDark) + 30_000 * flash
    }

    /// The road levels around the rider: bridges and tunnels the route follows, found again when the map or the terrain changed or the rider
    /// has moved 1 km on. Sets the dimming of the sun inside a tunnel.
    private func updateRoadLevels(route: LocalRoute) {
        let bridges = landCover?.bridges.count ?? 0, tunnels = landCover?.tunnels.count ?? 0, tiles = tilesArrived
        var unchanged = false
        if let key = roadLevelsKey { unchanged = key.bridges == bridges && key.tunnels == tunnels && key.tiles == tiles && abs(key.centre - distance) < 1000 }
        if !unchanged {
            roadLevelsKey = (bridges, tunnels, tiles, distance)
            if bridges + tunnels == 0 { roadLevels = RoadLevels() } else {
                let sampler = self.sampler
                roadLevels = RoadLevels.make(route: route, landCover: landCover, from: distance - 500, to: distance + 1500) { east, north in
                    sampler?.height(east: east, north: north)
                }
            }
        }
        let dark = roadLevels.darkness(at: distance)
        if abs(dark - tunnelDark) > 0.01 {
            tunnelDark = dark
            sun.light.intensity = currentSunIntensity(flash: lastFlash)
        }
    }

    /// Stars and moon, and the material of the lamp light, for the time of day.
    private func configureNight(_ environment: LiveEnvironment) {
        let isClear = !environment.sky.hasObjectHaze && model.settings.nightLights
        func show(_ entity: ModelEntity, _ share: Float, _ mesh: @autoclosure () -> MeshData, _ pixels: @autoclosure () -> [UInt8], _ width: Int, _ height: Int, _ name: String) {
            entity.model = nil
            guard isClear, share > 0.01, let resource = try? MeshResource.generate(from: [descriptor(mesh(), name: name)]),
                  let texture = try? makeTexture(rgba: pixels(), width: width, height: height, mipmaps: false) else { return }
            var material = UnlitMaterial()
            material.color = .init(tint: .white, texture: .init(texture))
            material.faceCulling = .none
            entity.model = ModelComponent(mesh: resource, materials: [material])
        }
        let sun = environment.sunElevation
        show(stars, NightSky.stars(sunElevation: sun), NightSky.starMesh(radius: 119_700), NightSky.starPixels(environment: environment), NightSky.brightnesses, NightSky.heights, "stars")
        show(moon, NightSky.moon(sunElevation: sun), NightSky.moonMesh(direction: NightSky.moonDirection(sunAzimuth: environment.sunAzimuth), radius: 119_500),
             NightSky.moonPixels(environment: environment), NightSky.moonSize, NightSky.moonSize, "moon")
        lampMaterial = nil
        veilMaterial = nil
        veilShare = 0
        let light = NightSky.lamps(sunElevation: sun)
        guard model.settings.nightLights, light > 0.01,
              let texture = try? makeTexture(rgba: LampLight.pixels(strength: light), width: LampLight.size * 2, height: LampLight.size, mipmaps: true, alpha: true) else { return }
        let c = LampLight.colour
        var material = UnlitMaterial()
        material.color = .init(tint: UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1), texture: .init(texture))
        material.blending = .transparent(opacity: .init(floatLiteral: 1))
        material.faceCulling = .none
        material.writesDepth = false          // (or the clear corners of one shine cut a piece out of the next)
        lampMaterial = material
        veilShare = model.settings.fogGlow ? FogGlow.strength(sunElevation: sun, sky: environment.sky) : 0
        loadVeil()
    }

    private func configureLeaves() {
        for tile in leafTiles { tile.removeFromParent() }
        leafTiles = []
        leafKinds = []
        guard model.settings.fallingLeaves, let environment, environment.season == .autumn || environment.season == .spring else { return }
        let petals = environment.season == .spring
        guard let leafGraph = leafGraphs[petals] else { return loadLeafGraph(petals: petals) }
        do {
            var material = leafGraph
            let colours = try makeTexture(rgba: Array(colourTable(environment).prefix(ObjectPalette.count * 4)), width: ObjectPalette.count, height: 1, mipmaps: false)
            try material.setParameter(name: LeafGraph.coloursInput, value: .textureResource(colours))
            material.faceCulling = .none
            for kind in FallingLeaves.Kind.allCases where leafMeshes[kind] == nil { leafMeshes[kind] = try MeshResource.generate(from: [descriptor(FallingLeaves.mesh(kind), name: "leaves")]) }
            guard let mesh = leafMeshes[petals ? .white : .leaves] else { return }
            leafKinds = Array(repeating: petals ? .white : .leaves, count: 12)
            leafTiles = (0..<12).map { _ in
                let tile = ModelEntity(mesh: mesh, materials: [material])
                tile.isEnabled = false
                leavesRoot.addChild(tile)
                return tile
            }
        } catch { leafProblem = String(describing: error) }
    }

    /// Glitter and foam as the sun and the weather want them, on the water that is there.
    private func configureShine() {
        shineMaterial = nil
        if model.settings.waterShine, let environment, environment.season != .winter {
            guard let shineGraph else { return loadShineGraph() }
            do {
                var material = shineGraph
                let sky = environment.sky, colour = SunLight.color(elevation: environment.sunElevation), light = SunLight.linear(SunLight.unlitFactor(elevation: environment.sunElevation))
                func set(_ input: WaterShineGraph.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
                // After the sun the moon has its path on the water (they never shine together).
                let moonPath = model.settings.moonPath && model.settings.nightLights ? WaterShine.moonPath(elevation: environment.sunElevation, sky: sky, season: environment.season) : 0
                let shine = moonPath > 0.01 ? NightSky.moonColour * 0.62 * moonPath : colour
                try set(.sun, .simd3Float(moonPath > 0.01 ? NightSky.moonDirection(sunAzimuth: environment.sunAzimuth) : environment.sunDirection))
                try set(.sunColour, .color(CGColor(srgbRed: CGFloat(shine.x), green: CGFloat(shine.y), blue: CGFloat(shine.z), alpha: 1)))
                try set(.glitter, .float(moonPath > 0.01 ? 0.8 : WaterShine.glitter(elevation: environment.sunElevation, sky: sky, season: environment.season)))
                try set(.foam, .float(0.85))
                try set(.foamLight, .float(0.8 * light))
                try set(.fogLength, .float(sky.hasObjectHaze ? Float(sky.hazeLength) : 5000))
                material.writesDepth = false
                shineMaterial = material
            } catch { shineProblem = String(describing: error) }
        }
        for water in Array(waterEntities.values) + Array(streamEntities.values) { shine(on: water) }
    }

    /// Snow and cracks on frozen lakes; made once for a light. Not in fog (it would shine through it).
    private func configureIce() {
        iceMaterials = nil
        guard model.settings.lakeIce, let environment, environment.season == .winter, !environment.sky.hasObjectHaze, !iceBuilding else { return }
        iceBuilding = true
        let started = generation
        Task {
            if icePixels == nil { icePixels = await Task.detached(priority: .utility) { (LakeIce.pixels(), LakeIce.rimPixels()) }.value }
            iceBuilding = false
            guard started == generation else { return configureIce() }
            let tint = CGFloat(SunLight.unlitFactor(elevation: environment.sunElevation))
            guard let icePixels, let ice = try? makeTexture(rgba: icePixels.0, width: LakeIce.size, height: LakeIce.size, mipmaps: true, alpha: true),
                  let rim = try? makeTexture(rgba: icePixels.1, width: LakeIce.rimSize, height: LakeIce.rimSize, mipmaps: true, alpha: true) else { return }
            iceMaterials = [ice, rim].map { texture in
                var material = seeThrough(texture)
                material.color.tint = UIColor(red: tint, green: tint, blue: tint, alpha: 1)
                material.color.texture?.sampler = Self.repeatSampler
                return material
            }
            for (k, lakes) in windowIce { if let water = waterEntities[k] { addIce(lakes, to: water) } }
        }
    }

    private func addIce(_ layers: [MeshData], to water: ModelEntity) {
        guard let iceMaterials, water.findEntity(named: "ice") == nil else { return }
        for (n, mesh) in layers.enumerated() where !mesh.isEmpty {
            guard let resource = try? MeshResource.generate(from: [descriptor(mesh, name: "ice")]) else { continue }
            let layer = ModelEntity(mesh: resource, materials: [iceMaterials[n]])
            layer.name = "ice"
            layer.components.set(DynamicLightShadowComponent(castsShadow: false))
            water.addChild(layer)
        }
    }

    private func shine(on water: ModelEntity) {
        guard let layer = water.findEntity(named: "shine") as? ModelEntity else { return }
        layer.isEnabled = shineMaterial != nil
        if let shineMaterial { layer.model?.materials = [shineMaterial] }
    }

    private func loadShineGraph() {
        guard !shineLoading, shineProblem == nil else { return }
        shineLoading = true
        Task {
            do { shineGraph = try await ShaderGraphMaterial(named: WaterShineGraph.materialPath, from: Data(WaterShineGraph.usda().utf8)) } catch { shineProblem = String(describing: error) }
            shineLoading = false
            if shineGraph != nil { configureShine() }
        }
    }

    // MARK: The light of the bike

    private func configureBikeLight() {
        beamMaterial = nil
        beamStart = nil
        tailLight.model = nil
        guard model.settings.nightLights,
              let beam = try? makeTexture(rgba: BikeLight.pixels(), width: BikeLight.columns, height: BikeLight.rows, mipmaps: true, alpha: true),
              let glow = try? makeTexture(rgba: LampLight.pixels(strength: 1), width: LampLight.size * 2, height: LampLight.size, mipmaps: true, alpha: true) else { return }
        func material(_ colour: SIMD3<Float>, _ texture: TextureResource) -> UnlitMaterial {
            var material = UnlitMaterial()
            material.color = .init(tint: UIColor(red: CGFloat(colour.x), green: CGFloat(colour.y), blue: CGFloat(colour.z), alpha: 1), texture: .init(texture, sampler: Self.edgeSampler))
            material.blending = .transparent(opacity: .init(floatLiteral: 1))
            material.faceCulling = .none
            material.writesDepth = false
            return material
        }
        beamMaterial = material(BikeLight.colour, beam)
        if let mesh = try? MeshResource.generate(from: [descriptor(BikeLight.tailMesh(), name: "tail light")]) {
            tailLight.model = ModelComponent(mesh: mesh, materials: [material(BikeLight.tail, glow)])
        }
    }

    /// On after sunset and in tunnels. The surface under the beam stays where it is for some metres, the picture on it moves with the bike.
    private func updateBikeLight(route: LocalRoute, sport: LiveSport) {
        let light = environment.map { NightSky.lamps(sunElevation: $0.sunElevation) } ?? 0
        let isOn = beamMaterial != nil && sport == .cycling && (light > 0.3 || tunnelDark > 0.5)
        tailLight.isEnabled = isOn
        guard isOn, var material = beamMaterial, let sampler else { bikeBeam.isEnabled = false; beamStart = nil; return }
        let front = distance + BikeLight.start
        // (Also when better heights have arrived: on the coarse ones it can lie under the road.)
        if beamTiles != tilesArrived || beamStart.map({ front < $0 || front > $0 + BikeLight.spare }) ?? true {
            beamTiles = tilesArrived
            let mesh = BikeLight.mesh(from: front, route: route, surfaces: surfaces, levels: roadLevels) { sampler.height(east: $0, north: $1) }
            guard !mesh.isEmpty, let resource = try? MeshResource.generate(from: [descriptor(mesh, name: "beam")]) else { bikeBeam.isEnabled = false; return }
            bikeBeam.model = ModelComponent(mesh: resource, materials: [material])
            beamStart = front
        }
        guard let beamStart else { return }
        bikeBeam.isEnabled = true
        // (The offset counts from the top of the picture, the coordinates of the mesh from its bottom.)
        material.textureCoordinateTransform = .init(offset: SIMD2(0, Float((front - beamStart) / BikeLight.reach)))
        bikeBeam.model?.materials = [material]
    }

    // MARK: Shadows of clouds, rainbow, aircraft, balloons

    /// (Before the materials are made: they take the picture.)
    private func configureCloudShadows(_ environment: LiveEnvironment) {
        cloudShadeAmount = model.settings.cloudShadows ? CloudShade.amount(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation) : 0
        let isOn = cloudShadeAmount > 0, size = isOn ? CloudShade.size : 1
        cloudShadows = try? makeTexture(rgba: isOn ? CloudShade.pattern(cover: environment.sky.cloudCover) : [0, 0, 0, 255], width: size, height: size, mipmaps: isOn, isData: true)
        if cloudShadows == nil { cloudShadeAmount = 0 }
        guard isOn, farGraph == nil, !farLoading, farProblem == nil else { return }
        farLoading = true
        Task {
            do { farGraph = try await ShaderGraphMaterial(named: FarGroundGraph.materialPath, from: Data(FarGroundGraph.usda().utf8)) } catch { farProblem = String(describing: error) }
            farLoading = false
            for (id, entity) in terrainEntities where id.zoom != 14 && entity.model != nil { if let material = coarseGround(id) { entity.model?.materials = [material] } }
        }
    }

    /// (All materials that show the shadows have the same two names for them.)
    /// The sun, wetness and snow for the finish of the ground and the road (`SurfaceFinish`).
    private func setFinish(on material: inout ShaderGraphMaterial, kind: Float) throws {
        guard !finish.isEmpty, let environment else { return }
        let light = SunLight.color(elevation: environment.sunElevation) * (SunLight.strength(elevation: environment.sunElevation) * environment.sky.sunVisibility)
        func set(_ input: SurfaceFinish.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
        try set(.finishSun, .simd3Float(environment.sunDirection))
        try set(.finishLight, .color(CGColor(srgbRed: CGFloat(light.x), green: CGFloat(light.y), blue: CGFloat(light.z), alpha: 1)))
        try set(.finishWet, .float(model.settings.weather.precipitation == .rain ? 1 : 0))
        try set(.finishSnow, .float(environment.season == .winter ? 1 : 0))
        try set(.finishKind, .float(kind))
        if finish.contains(.snowGlow) {
            let snow = SnowGlow.levels(environment)
            try set(.finishSnowShade, .simd3Float(snow.shade))
            try set(.finishSnowSun, .simd3Float(snow.sun))
            try set(.finishSnowFrom, .float(SnowGlow.lowest(environment)))
        }
        guard finish.contains(.relief), let relief = kind == 0 ? groundRelief : roadRelief else { return }
        try material.setParameter(name: SurfaceRelief.Input.reliefFine.rawValue, value: .textureResource(relief.fine))
        try material.setParameter(name: SurfaceRelief.Input.reliefWide.rawValue, value: .textureResource(relief.wide))
        if let surface = RoadSurface.allCases.first(where: { $0.finishCode == kind }) {
            try material.setParameter(name: SurfaceRelief.Input.reliefShares.rawValue, value: .simd3Float(SurfaceRelief.shares(surface)))
        }
    }

    private func reliefTextures(_ maps: SurfaceRelief.Maps) async throws -> ReliefTextures {
        ReliefTextures(fine: try await reliefTexture(maps.fine), wide: try await reliefTexture(maps.wide))
    }

    /// A normal map with the smaller levels that were baked with it. `tangent`: for the normals of a material without a graph.
    private func reliefTexture(_ map: NormalMap, tangent: Bool = false) async throws -> TextureResource {
        let levels = map.levels.enumerated().map { level, bytes in TextureResource.Contents.MipmapLevel.mip(data: Data(bytes), bytesPerRow: max(map.size >> level, 1) * map.channels) }
        let pixel: MTLPixelFormat = map.channels == 4 ? .rgba8Unorm : .rg8Unorm
        return try await TextureResource(dimensions: .dimensions(width: map.size, height: map.size), format: tangent ? .normal(.xy, pixelFormat: pixel) : .raw(pixelFormat: pixel),
                                         contents: .init(mipmapLevels: levels))
    }

    /// Bakes the relief of the walls, once; walls that are there already get it then.
    private func loadWallRelief() {
        guard wallRelief == nil, !wallReliefLoading else { return }
        wallReliefLoading = true
        Task {
            let baked = await Task.detached { WallRelief.bake() }.value
            for (pattern, map) in baked.maps { wallReliefMaps[pattern] = try? await reliefTexture(map, tangent: true) }
            wallRelief = baked
            wallReliefLoading = false
            guard model.settings.render.contains(.normals) else { return }
            wallMaterials = [:]
            for entity in detailWallEntities.values.joined() where entity.name.hasPrefix("wall ") {
                guard let index = Int(entity.name.dropFirst(5)) else { continue }
                let band = environment?.sky.hasObjectHaze == true ? SkyConditions.hazeBand(distance: distanceToRider(entity)) : 0
                if let material = wallMaterial(index, band: band) { entity.model?.materials = [material] }
            }
        }
    }

    /// The roughness of a way (`nil`: the ground) and the sky that it shows when it is wet.
    private func setRoughness(on material: inout ShaderGraphMaterial, look: RoadLook?, clear: Float = 1) throws {
        guard finish.contains(.roughness), let environment else { return }
        if openPicture == nil {
            openPicture = try makeTexture(rgba: SurfaceRoughness.openPixel(sun: openSun, sky: Float(1 - tunnelDark)), width: 1, height: 1, mipmaps: false, isData: true)
        }
        func set(_ input: SurfaceRoughness.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
        let isWet = model.settings.weather.precipitation == .rain, sky = environment.sky
        func colour(_ c: SIMD3<Float>) -> MaterialParameters.Value { .color(CGColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)) }
        try set(.finishShine, .float(SurfaceRoughness.sunShare(sky) * clear))
        // (A wet road with the sky in it, `roadMirrors`, has it from there already.)
        let hasSky = roadMirrors && look.map { RoadDetail.suits($0.surface) } == true
        try set(.finishSky, colour(isWet && !hasSky ? SkyBaker.horizonColor(sunElevation: environment.sunElevation, sky: sky) : .zero))
        if let look { try set(.finishRoad, .simd3Float(MaterialTable.road(look.surface, wet: isWet, snowy: look.snowy))) }
        try set(.finishStreets, .float(look?.isStreets == true ? 1 : 0))
        if let openPicture { try set(.finishOpen, .textureResource(openPicture)) }
    }

    /// No shine where a mountain hides the sun, nor in a tunnel. (Between trees there is always some sun.)
    private func updateOpen(dt: Double) {
        guard finish.contains(.roughness), let openPicture, let environment else { return }
        openCheck -= dt
        if openCheck <= 0, let sampler {
            openCheck = 0.4
            let eye = camera.position(relativeTo: root)
            openWanted = SunGlare.open(eye: SIMD3<Double>(eye), direction: SIMD3<Double>(environment.sunDirection), heightAt: { sampler.height(east: $0, north: $1) }, isWood: { _, _ in false })
        }
        openSun += (openWanted - openSun) * Float(min(dt * 2, 1))
        let sky = Float(1 - tunnelDark), steps = SIMD2(Int((openSun * sky * 32).rounded()), Int((sky * 32).rounded()))
        guard steps != openSteps, let image = try? Self.makeImage(rgba: SurfaceRoughness.openPixel(sun: Float(steps.x) / 32, sky: Float(steps.y) / 32), width: 1, height: 1, alpha: false) else { return }
        openSteps = steps
        do { try openPicture.replace(withImage: image, options: .init(semantic: .raw, mipmapsMode: .none)) } catch { roadProblem = String(describing: error) }
    }

    private func setCloudShade(on material: inout ShaderGraphMaterial) throws {
        guard let cloudShadows else { return }
        try material.setParameter(name: FarGroundGraph.Input.clouds.rawValue, value: .textureResource(cloudShadows))
        try material.setParameter(name: FarGroundGraph.Input.shade.rawValue, value: .float(cloudShadeAmount))
    }

    /// The material of the light in fog, loaded once; the balls that are there already get it then.
    private func loadVeil() {
        guard veilShare > 0.02, veilGraph != nil || (!veilLoading && veilProblem == nil) else { return }
        guard var material = veilGraph else {
            veilLoading = true
            Task {
                do { veilGraph = try await ShaderGraphMaterial(named: FogGlow.materialPath, from: Data(FogGlow.usda().utf8)) } catch { veilProblem = String(describing: error) }
                veilLoading = false
                loadVeil()
            }
            return
        }
        do { try material.setParameter(name: FogGlow.strengthInput, value: .float(veilShare)) } catch { veilProblem = String(describing: error) }
        material.writesDepth = false
        material.faceCulling = .none
        veilMaterial = material
        for lamps in detailLamps.values {
            guard let veil = lamps.findEntity(named: "veil") as? ModelEntity else { continue }
            veil.model?.materials = [material]
            veil.isEnabled = true
        }
    }

    private func configureHalo(_ environment: LiveEnvironment) {
        halo.isEnabled = false
        guard model.settings.skyHalo, let ring = SkyHalo.light(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation), ring.light == .sun || model.settings.nightLights,
              let texture = try? makeTexture(rgba: SkyHalo.pixels(ring.light, strength: ring.strength), width: SkyHalo.width, height: SkyHalo.height, mipmaps: false, alpha: true) else { return }
        let direction = ring.light == .sun ? environment.sunDirection : NightSky.moonDirection(sunAzimuth: environment.sunAzimuth)
        guard let mesh = try? MeshResource.generate(from: [descriptor(SkyHalo.mesh(around: direction), name: "halo")]) else { return }
        halo.model = ModelComponent(mesh: mesh, materials: [seeThrough(texture)])
        halo.components.set(DynamicLightShadowComponent(castsShadow: false))
        halo.isEnabled = true
    }

    /// The red lamps on wind turbines, masts and chimneys of a piece.
    private func addBeacons(_ places: [SIMD3<Float>], _ j: Int) {
        guard !places.isEmpty, model.settings.warningLights, let environment, WarningLights.show(sunElevation: environment.sunElevation) else { return }
        if beaconLook == nil, let texture = try? makeTexture(rgba: RoadTraffic.shine(), width: RoadTraffic.shineSize, height: RoadTraffic.shineSize, mipmaps: true, alpha: true) {
            var material = seeThrough(texture)
            let c = WarningLights.colour
            material.color.tint = UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
            beaconLook = (.generatePlane(width: 2, height: 2), material)
        }
        guard let beaconLook else { return }
        let all = Entity()
        for place in places {
            let lamp = ModelEntity(mesh: beaconLook.mesh, materials: [beaconLook.material])
            lamp.position = place
            lamp.components.set(DynamicLightShadowComponent(castsShadow: false))
            all.addChild(lamp)
        }
        sceneryRoot.addChild(all)
        detailBeacons[j] = all
    }

    private func updateBeacons(dt: Double, eye: SIMD3<Float>) {
        guard !detailBeacons.isEmpty, let environment else { return }
        beaconClock += dt
        let glow = WarningLights.glow(time: beaconClock) * NightSky.lamps(sunElevation: environment.sunElevation) * (tunnelDark < 0.5 ? 1 : 0)
        for all in detailBeacons.values {
            if all.isEnabled != (glow > 0.01) { all.isEnabled = glow > 0.01 }
            guard glow > 0.01 else { continue }
            for lamp in all.children {
                let toEye = eye - lamp.position(relativeTo: root), away = simd_length(toEye)
                lamp.orientation = WarningLights.facing(toEye)
                lamp.scale = SIMD3(repeating: WarningLights.size(away: away))
                lamp.components.set(OpacityComponent(opacity: glow * (1 - environment.sky.objectHaze(distance: Double(away)))))
            }
        }
    }

    private func configureRainbow(_ environment: LiveEnvironment) {
        rainbow.isEnabled = false
        let strength = model.settings.rainbow ? Rainbow.strength(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation) : 0
        guard strength > 0.02, let texture = try? makeTexture(rgba: Rainbow.pixels(strength: strength), width: Rainbow.width, height: Rainbow.height, mipmaps: false, alpha: true),
              let mesh = try? MeshResource.generate(from: [descriptor(Rainbow.mesh(sun: environment.sunDirection), name: "rainbow")]) else { return }
        rainbow.model = ModelComponent(mesh: mesh, materials: [seeThrough(texture)])
        rainbow.components.set(DynamicLightShadowComponent(castsShadow: false))
        rainbow.isEnabled = true
    }

    /// Unlit, with the alpha of its picture, seen from both sides.
    private func seeThrough(_ texture: TextureResource) -> UnlitMaterial {
        var material = UnlitMaterial()
        material.color = .init(tint: .white, texture: .init(texture, sampler: Self.edgeSampler))
        material.blending = .transparent(opacity: .init(floatLiteral: 1))
        material.writesDepth = false
        material.faceCulling = .none
        return material
    }

    private func configureAircraft(_ environment: LiveEnvironment) {
        for entity in aircraft { entity.removeFromParent() }
        aircraft = []
        configureAircraftLights(environment)
        guard model.settings.aircraft, HighFlight.flies(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation) else { return }
        // Up there the light is that of a higher sun, and by day the air in between makes it pale.
        let light = SunLight.color(elevation: environment.sunElevation + 6), colour = simd_mix(light, SIMD3(repeating: 1), SIMD3(repeating: 0.35))
        guard let texture = try? makeTexture(rgba: HighFlight.pixels(colour: colour), width: HighFlight.width, height: HighFlight.rows, mipmaps: true, alpha: true),
              let trail = try? MeshResource.generate(from: [descriptor(HighFlight.trailMesh(), name: "trail")]),
              let body = try? MeshResource.generate(from: [descriptor(HighFlight.aircraftMesh(), name: "aircraft")]) else { return }
        var metal = UnlitMaterial(color: UIColor(red: 0.86 * CGFloat(colour.x), green: 0.88 * CGFloat(colour.y), blue: 0.92 * CGFloat(colour.z), alpha: 1))
        metal.faceCulling = .none
        metal.writesDepth = false
        metal.blending = .transparent(opacity: .init(floatLiteral: 1))
        for _ in 0..<4 {
            let entity = ModelEntity(mesh: trail, materials: [seeThrough(texture)]), plane = ModelEntity(mesh: body, materials: [metal])
            for one in [entity, plane] {
                one.components.set(ModelSortGroupComponent(group: skyOrder, order: 0))
                one.components.set(DynamicLightShadowComponent(castsShadow: false))
            }
            entity.addChild(plane)
            entity.isEnabled = false
            root.addChild(entity)
            aircraft.append(entity)
        }
    }

    /// By night only the lamps of the airliners are seen.
    private func configureAircraftLights(_ environment: LiveEnvironment) {
        for one in aircraftLights { one.entity.removeFromParent() }
        aircraftLights = []
        guard model.settings.aircraft, model.settings.aircraftLights, AircraftLights.show(sunElevation: environment.sunElevation, sky: environment.sky),
              let texture = try? makeTexture(rgba: RoadTraffic.shine(), width: RoadTraffic.shineSize, height: RoadTraffic.shineSize, mipmaps: true, alpha: true) else { return }
        let share = AircraftLights.strength(sunElevation: environment.sunElevation)
        let lamps = AircraftLights.Lamp.allCases.compactMap { lamp -> (mesh: MeshResource, material: UnlitMaterial)? in
            guard let mesh = try? MeshResource.generate(from: [descriptor(AircraftLights.mesh(lamp), name: "aircraft lamp")]) else { return nil }
            var material = seeThrough(texture)
            let c = AircraftLights.colour(lamp)
            material.color.tint = UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
            material.blending = .transparent(opacity: .init(floatLiteral: share))
            return (mesh, material)
        }
        guard lamps.count == AircraftLights.Lamp.allCases.count else { return }
        for _ in 0..<4 {
            let plane = Entity(), parts = lamps.map { ModelEntity(mesh: $0.mesh, materials: [$0.material]) }
            for part in parts {
                part.components.set(ModelSortGroupComponent(group: skyOrder, order: 0))
                part.components.set(DynamicLightShadowComponent(castsShadow: false))
                plane.addChild(part)
            }
            plane.isEnabled = false
            root.addChild(plane)
            aircraftLights.append((plane, parts[AircraftLights.Lamp.flash.rawValue]))
        }
    }

    private func configureMeteors(_ environment: LiveEnvironment) {
        meteor.isEnabled = false
        meteorsFall = model.settings.shootingStars && ShootingStars.fall(sunElevation: environment.sunElevation, sky: environment.sky)
        guard meteorsFall, meteor.model == nil, let texture = try? makeTexture(rgba: ShootingStars.pixels(), width: ShootingStars.columns, height: ShootingStars.rows, mipmaps: false, alpha: true),
              let mesh = try? MeshResource.generate(from: [descriptor(ShootingStars.mesh(), name: "shooting star")]) else { return }
        meteor.model = ModelComponent(mesh: mesh, materials: [seeThrough(texture)])
        meteor.components.set(DynamicLightShadowComponent(castsShadow: false))
    }

    private func updateMeteors(dt: Double, eye: SIMD3<Float>) {
        guard meteorsFall else { return }
        meteorClock += dt
        let number = ShootingStars.number(time: meteorClock)
        if number != meteorSlot {
            meteorSlot = number
            meteorAhead = lastHeading ?? 0
        }
        let streak = tunnelDark < 0.5 ? ShootingStars.streak(time: meteorClock, ahead: meteorAhead) : nil
        if meteor.isEnabled != (streak != nil) { meteor.isEnabled = streak != nil }
        guard let streak else { return }
        let place = ShootingStars.place(streak)
        meteor.position = eye + place.position
        meteor.orientation = place.orientation
        meteor.scale = place.scale
        meteor.components.set(OpacityComponent(opacity: streak.light))
    }

    private func clearBalloons() {
        for piece in balloons.values { for one in piece.list { one.entity.removeFromParent() } }
        balloons = [:]
        balloonMeshes = []
        flame = nil
        balloonCheck = 0
    }

    private func updateSky(dt: Double) {
        let eye = camera.position(relativeTo: root), isOutside = tunnelDark < 0.5
        rainbow.position = eye
        halo.position = eye
        updateBeacons(dt: dt, eye: eye)
        updateMeteors(dt: dt, eye: eye)
        if !aircraft.isEmpty || !aircraftLights.isEmpty {
            flightClock += dt
            let flights = HighFlight.flights(time: flightClock)
            for (k, one) in aircraftLights.enumerated() {
                one.entity.isEnabled = k < flights.count && isOutside
                guard k < flights.count else { continue }
                one.entity.position = eye
                one.entity.components.set(OpacityComponent(opacity: flights[k].clear))
                for (part, lamp) in zip(one.entity.children, AircraftLights.Lamp.allCases) {
                    let place = AircraftLights.place(lamp, flight: flights[k])
                    part.position = place.position
                    part.orientation = place.orientation
                    part.scale = SIMD3(repeating: place.scale)
                }
                one.flash.isEnabled = AircraftLights.flashes(number: flights[k].number, time: flightClock)
            }
            for (k, entity) in aircraft.enumerated() {
                entity.isEnabled = k < flights.count && isOutside
                guard k < flights.count else { continue }
                entity.position = eye + flights[k].position
                entity.components.set(OpacityComponent(opacity: flights[k].clear))
                entity.orientation = simd_quatf(angle: flights[k].turn, axis: [0, 1, 0])
            }
        }
        balloonClock += dt
        balloonCheck -= dt
        if balloonCheck <= 0, let route, let sampler, let environment, let material = figureMaterial {
            balloonCheck = 2
            let fly = model.settings.balloons && HotAirBalloons.fly(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation)
            let wanted = fly ? HotAirBalloons.pieces(at: distance, total: route.totalMeters) : []
            for k in Array(balloons.keys) where !wanted.contains(k) && (!fly || balloons[k]!.list.allSatisfy { HotAirBalloons.clear(away: simd_distance($0.entity.position, rider.position)) < 0.01 }) { for one in balloons.removeValue(forKey: k)?.list ?? [] { one.entity.removeFromParent() } }
            if fly, balloonMeshes.isEmpty { buildAnimalMeshes("balloon", into: \.balloonMeshes) { (0..<HotAirBalloons.looks).map(HotAirBalloons.mesh) } }
            if fly, flame == nil, model.settings.burnerFlames,
               let texture = try? makeTexture(rgba: BurnerFlame.pixels(glow: BurnerFlame.glow(sunElevation: environment.sunElevation)), width: BurnerFlame.width, height: BurnerFlame.rows, mipmaps: true, alpha: true),
               let mesh = try? MeshResource.generate(from: [descriptor(BurnerFlame.mesh(), name: "flame")]) { flame = (mesh, seeThrough(texture)) }
            for k in wanted where balloons[k] == nil && balloonMeshes.count == HotAirBalloons.looks {
                guard let list = HotAirBalloons.balloons(piece: k, route: route, heightAt: { sampler.height(east: $0, north: $1, zoom: 12) }) else { continue }
                balloons[k] = (balloonClock, list.map { balloon in
                    let entity = ModelEntity(mesh: balloonMeshes[balloon.look], materials: [material])
                    entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                    entity.orientation = simd_quatf(angle: balloon.own * 6, axis: [0, 1, 0])
                    sceneryRoot.addChild(entity)
                    let fire = flame.map { ModelEntity(mesh: $0.mesh, materials: [$0.material]) }
                    if let fire {
                        fire.components.set(DynamicLightShadowComponent(castsShadow: false))
                        fire.isEnabled = false
                        entity.addChild(fire)
                    }
                    return (entity, fire, balloon)
                })
            }
        }
        for piece in balloons.values {
            for one in piece.list {
                let time = balloonClock - piece.since
                one.entity.position = HotAirBalloons.position(one.balloon, time: time)
                let clear = HotAirBalloons.clear(away: simd_distance(one.entity.position, rider.position), age: time)
                one.entity.isEnabled = clear > 0.005
                setClear(one.entity, clear)
                guard let fire = one.flame else { continue }
                let burns = BurnerFlame.burns(one.balloon, time: time)
                fire.isEnabled = burns > 0.01
                if burns > 0.01 { fire.components.set(OpacityComponent(opacity: burns)) }
            }
        }
    }

    // MARK: Paragliders and the glare of the sun

    private func clearGliders() {
        for one in gliders.values.joined() { one.entity.removeFromParent() }
        gliders = [:]
        gliderMeshes = []
        gliderCheck = 0
    }

    private func updateGliders(dt: Double) {
        gliderCheck -= dt
        if gliderCheck <= 0, let route, let sampler, let environment, let material = figureMaterial {
            gliderCheck = 2
            let fly = model.settings.paragliders && Paragliders.fly(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation, season: environment.season)
            let wanted = fly ? Paragliders.pieces(at: distance, total: route.totalMeters) : []
            for k in Array(gliders.keys) where !wanted.contains(k) { for one in gliders.removeValue(forKey: k) ?? [] { one.entity.removeFromParent() } }
            if !wanted.isEmpty, gliderMeshes.isEmpty { gliderMeshes = (0..<Paragliders.looks).compactMap { try? MeshResource.generate(from: [figureDescriptor(Paragliders.mesh(look: $0), name: "paraglider")]) } }
            for k in wanted where gliders[k] == nil && gliderMeshes.count == Paragliders.looks {
                guard let list = Paragliders.gliders(piece: k, route: route, heightAt: { sampler.height(east: $0, north: $1, zoom: 12) }) else { continue }
                gliders[k] = list.map { glider in
                    let entity = ModelEntity(mesh: gliderMeshes[glider.look], materials: [material])
                    entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                    entity.isEnabled = false
                    sceneryRoot.addChild(entity)
                    return (entity, glider)
                }
            }
        }
        for one in gliders.values.joined() {
            let pose = Paragliders.pose(one.glider, time: balloonClock), clear = Paragliders.clear(away: simd_distance(pose.position, rider.position))
            if one.entity.isEnabled != (clear > 0.005) { one.entity.isEnabled = clear > 0.005 }
            guard clear > 0.005 else { continue }
            one.entity.position = pose.position
            one.entity.orientation = pose.orientation
            setClear(one.entity, clear)
        }
    }

    private func configureGlare(_ environment: LiveEnvironment) {
        glare.model = nil
        glare.isEnabled = false
        glareTexture = nil
        glareStep = -1
        glareWanted = 0
        glareOpen = 0
        let share = SunGlare.share(sunElevation: environment.sunElevation, sky: environment.sky)
        guard model.settings.sunGlare, share > 0.01 else { return }
        let colour = simd_mix(SunLight.color(elevation: environment.sunElevation), SIMD3(repeating: 1), SIMD3(repeating: 0.25)) * share
        glareTexture = try? makeTexture(rgba: SunGlare.pixels(colour: colour), width: SunGlare.size, height: SunGlare.size, mipmaps: true)
        guard glareProgram == nil else { return }
        Task {
            // (Light that is added to the picture, not painted over it.)
            var description = UnlitMaterial.Program.Descriptor()
            description.blendMode = .add
            glareProgram = await UnlitMaterial.Program(descriptor: description)
        }
    }

    /// The shine stands in front of the eye in the direction of the sun, as strong as the way to the sun is free.
    private func updateGlare(dt: Double) {
        guard let glareTexture, let glareProgram, let sampler, let environment else { return }
        let sun = environment.sunDirection, eye = camera.position(relativeTo: root), view = camera.orientation(relativeTo: root)
        let facing = SunGlare.facing(angle: acos(min(max(simd_dot(view.act(SIMD3(0, 0, -1)), sun), -1), 1))) * (tunnelDark < 0.5 ? 1 : 0)
        glareCheck -= dt
        if glareCheck <= 0, facing > 0 {
            glareCheck = 0.2
            glareWanted = SunGlare.open(eye: SIMD3<Double>(eye), direction: SIMD3<Double>(sun), heightAt: { sampler.height(east: $0, north: $1) }, isWood: { [landCover] in landCover?.landClass(east: $0, north: $1) == .forest })
            if cloudSky.isEnabled {
                let direction = simd_quatf(angle: Float(-cloudAngle), axis: [0, 1, 0]).act(sun)
                glareWanted *= 1 - 0.9 * SkyBaker.cloudDensity(direction: direction, cover: environment.sky.cloudCover)
            }
        }
        glareOpen += (glareWanted - glareOpen) * Float(min(dt * 3, 1))
        let step = Int((facing * glareOpen * 24).rounded())
        glare.isEnabled = step > 0
        guard step > 0 else { return }
        if step != glareStep {
            glareStep = step
            let tint = CGFloat(Float(step) / 24 * SunGlare.strongest)
            var material = UnlitMaterial(program: glareProgram)
            material.color = .init(tint: UIColor(red: tint, green: tint, blue: tint, alpha: 1), texture: .init(glareTexture))
            material.blending = .transparent(opacity: .init(floatLiteral: 1))
            material.readsDepth = false
            material.writesDepth = false
            material.faceCulling = .none
            if glare.model == nil { glare.model = ModelComponent(mesh: .generatePlane(width: 1, height: 1), materials: [material]) } else { glare.model?.materials = [material] }
        }
        glare.position = view.inverse.act(sun) * 0.8
        glare.orientation = simd_quatf(from: SIMD3(0, 0, 1), to: simd_normalize(-glare.position))
        glare.scale = SIMD3(repeating: 1.6 * tan(SunGlare.reach))
    }

    // MARK: Boats and herds

    /// Makes the reeds around the rider again after some way or when the water has changed.
    private func updateReeds() {
        guard let route, let sampler, let environment, let objectMaterial, !reedsBuilding, !(reedBanks.isEmpty && reeds == nil) else { return }
        let here = route.point(at: distance)
        if let reedPlace, simd_distance(reedPlace, here) < ReedBelt.renew { return }
        reedPlace = here
        reedsBuilding = true
        let banks = reedBanks.keys.sorted().flatMap { reedBanks[$0] ?? [] }, season = environment.season, started = generation, serial = courseSerial
        Task {
            let (mesh, blades) = await Task.detached(priority: .utility) {
                ReedBelt.belt(ReedBelt.useful(banks), around: here, season: season, heightAt: { sampler.height(east: $0, north: $1) }, wayDistance: { route.distanceToRoute(east: $0, north: $1) })
            }.value
            reedsBuilding = false
            guard started == generation, serial == courseSerial else { return }
            var next: ModelEntity?
            // (The material of the trees moves them in the wind.)
            var shape = descriptor(mesh, name: "reeds", shaded: true, receives: true)
            let swaying = model.settings.reedsSway ? plantMaterial(band: -1) : nil
            if swaying != nil { shape.textureCoordinates = MeshBuffers.TextureCoordinates(ReedBelt.swaying(mesh, blades: blades)) }
            if !mesh.isEmpty, let resource = try? await MeshResource(from: [shape]) { next = ModelEntity(mesh: resource, materials: [swaying ?? objectMaterial]) }
            guard started == generation, serial == courseSerial else { return }
            reeds?.removeFromParent()
            reeds = next
            reedTriangles = mesh.triangleCount
            guard let next else { return }
            sceneryRoot.addChild(next)
            registerHaze(next, kind: swaying == nil ? .palette : .plants)
        }
    }

    private func clearBoats() {
        for list in boats.values { for one in list { one.entity.removeFromParent(); one.wake?.removeFromParent() } }
        boats = [:]
        wakeMaterial = nil
        boatMeshes = [:]
        wakeMeshes = [:]
        boatCheck = 0
    }

    private func updateBoats(dt: Double) {
        boatCheck -= dt
        if boatCheck <= 0, let environment, let material = figureMaterial {
            boatCheck = 2
            let isFair = model.settings.boats && LakeBoats.sail(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation, season: environment.season)
            // (The same lake comes with more than one window: every boat only once.)
            var taken = Set<SIMD2<Int>>(), wanted: [Int: [LakeBoats.Boat]] = [:]
            if isFair { for k in lakeBoats.keys.sorted() { wanted[k] = lakeBoats[k]?.filter { taken.insert($0.cell).inserted } } }
            for (k, list) in boats where list.map(\.boat) != wanted[k] { for one in list { one.entity.removeFromParent(); one.wake?.removeFromParent() }; boats[k] = nil }
            if isFair, model.settings.boatWakes, wakeMaterial == nil, let texture = try? makeTexture(rgba: BoatWake.pixels(light: SunLight.unlitFactor(elevation: environment.sunElevation)), width: BoatWake.columns, height: BoatWake.rows, mipmaps: true, alpha: true) { wakeMaterial = seeThrough(texture) }
            for (k, list) in wanted where boats[k] == nil && !list.isEmpty {
                func part(_ mesh: @autoclosure () -> MeshData, _ name: String) -> ModelEntity? {
                    if boatMeshes[name] == nil { boatMeshes[name] = try? MeshResource.generate(from: [figureDescriptor(mesh(), name: name)]) }
                    guard let resource = boatMeshes[name] else { return nil }
                    let entity = ModelEntity(mesh: resource, materials: [material])
                    entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                    return entity
                }
                guard let sloop = part(LakeBoats.mesh(.sailing), "sloop"), let rower = part(LakeBoats.mesh(.rowing), "rowing boat"), let right = part(LakeBoats.oarMesh(side: 1), "oar 1"), let left = part(LakeBoats.oarMesh(side: -1), "oar -1") else { continue }
                boats[k] = list.map { boat in
                    let entity = (boat.kind == .sailing ? sloop : rower).clone(recursive: false)
                    var oars: [ModelEntity] = []
                    if boat.kind == .rowing {
                        oars = [left.clone(recursive: false), right.clone(recursive: false)]
                        for (oar, side) in zip(oars, [Float(-1), 1]) { oar.position = LakeBoats.oarPlace(side: side); entity.addChild(oar) }
                    }
                    sceneryRoot.addChild(entity)
                    var wake: ModelEntity?
                    if let wakeMaterial, let mesh = wakeMeshes[k]?[boat.cell] ?? (try? MeshResource.generate(from: [descriptor(BoatWake.mesh(boat), name: "wake")])) {
                        let made = ModelEntity(mesh: mesh, materials: [wakeMaterial])
                        made.position = boat.centre + SIMD3(0, BoatWake.lift, 0)
                        made.components.set(DynamicLightShadowComponent(castsShadow: false))
                        sceneryRoot.addChild(made)
                        wake = made
                    }
                    return (entity, oars, wake, boat)
                }
            }
        }
        for one in boats.values.joined() {
            let pose = LakeBoats.pose(one.boat, time: birdClock)
            one.entity.isEnabled = simd_distance(pose.position, camera.position) < 1500
            one.wake?.isEnabled = one.entity.isEnabled
            guard one.entity.isEnabled else { continue }
            one.entity.position = pose.position
            one.entity.orientation = pose.orientation
            one.wake?.orientation = BoatWake.turn(one.boat, time: birdClock)
            let stroke = LakeBoats.stroke(time: birdClock + Double(one.boat.start))
            for (oar, side) in zip(one.oars, [Float(-1), 1]) { oar.orientation = simd_quatf(angle: stroke * side, axis: [0, 1, 0]) }
        }
    }

    private func removeHerd(_ k: Int) {
        for one in beasts.removeValue(forKey: k) ?? [] { one.body.removeFromParent() }
    }

    private func clearHerds() {
        for k in Array(beasts.keys) { removeHerd(k) }
        herds = [:]
        herdMeshes = []
        herdCheck = 0
    }

    /// The animals of the chunks that are drawn in full move; in the others they are part of the mesh.
    private func updateHerds(dt: Double) {
        herdClock += dt
        herdCheck -= dt
        if herdCheck <= 0, let objectMaterial, let sampler {
            herdCheck = 0.5
            func isShown(_ k: Int) -> Bool { chunks[k] != nil && chunkPlants[k]?.near?.isEnabled == true }
            for k in Array(herds.keys) where chunks[k] == nil { herds[k] = nil }
            for k in Array(beasts.keys) where herds[k] == nil || !isShown(k) { removeHerd(k) }
            let isFogged = environment?.sky.hasObjectHaze == true && !hazeObjectMaterials.isEmpty
            func material(_ band: Int) -> any Material { isFogged ? hazeObjectMaterials[min(band, hazeObjectMaterials.count - 1)] : objectMaterial }
            func part(_ mesh: MeshResource) -> ModelEntity {
                let entity = ModelEntity(mesh: mesh, materials: [objectMaterial])
                if shadowShare > 0 { entity.components.set(ImageBasedLightReceiverComponent(imageBasedLight: surfacesLit ? skyLight : noEnvironment)) }
                return entity
            }
            for (k, animals) in herds where beasts[k] == nil && isShown(k) {
                if herdMeshes.isEmpty {
                    herdMeshes = (0..<HerdLife.looks).compactMap { look in
                        let parts = HerdLife.meshes(look: look)
                        let made = [parts.body, parts.head, parts.leg].compactMap { try? MeshResource.generate(from: [descriptor($0, name: "animal \(look)", shaded: true, receives: true)]) }
                        return made.count == 3 ? (made[0], made[1], made[2]) : nil
                    }
                }
                guard herdMeshes.count == HerdLife.looks else { break }
                beasts[k] = animals.map { animal in
                    let meshes = herdMeshes[HerdLife.look(animal)], body = part(meshes.body), head = part(meshes.head)
                    head.position = HerdLife.neck(isCow: animal.isCow)
                    body.addChild(head)
                    let legs = HerdLife.legs(isCow: animal.isCow).map { leg in
                        let entity = part(meshes.leg)
                        entity.position = leg.place
                        body.addChild(entity)
                        return entity
                    }
                    sceneryRoot.addChild(body)
                    return Beast(body: body, head: head, legs: legs, animal: animal, ground: sampler.height(east: Double(animal.foot.x), north: Double(-animal.foot.z)) ?? .nan, band: -1)
                }
            }
            if isFogged {
                let place = rider.position(relativeTo: sceneryRoot)
                for (k, list) in beasts {
                    for (n, one) in list.enumerated() {
                        let band = SkyConditions.hazeBand(distance: Double(simd_distance(one.animal.foot, place)))
                        guard band != one.band else { continue }
                        beasts[k]?[n].band = band
                        for entity in [one.body, one.head] + one.legs { entity.model?.materials = [material(band)] }
                    }
                }
            }
        }
        guard let sampler else { return }
        for one in beasts.values.joined() {
            let pose = HerdLife.pose(one.animal, time: herdClock), east = Double(one.animal.foot.x) + pose.offset.x, north = Double(-one.animal.foot.z) + pose.offset.y
            let rise = Float((sampler.height(east: east, north: north) ?? one.ground) - one.ground)
            one.body.position = SIMD3(Float(east), one.animal.foot.y + (rise.isFinite ? rise : 0), Float(-north))
            one.body.orientation = simd_quatf(angle: -pose.turn, axis: [0, 1, 0])
            one.head.orientation = simd_quatf(angle: pose.head, axis: [0, 0, 1])
            for (leg, spec) in zip(one.legs, HerdLife.legs(isCow: one.animal.isCow)) { leg.orientation = simd_quatf(angle: pose.stride * spec.side, axis: [0, 0, 1]) }
        }
    }

    // MARK: Cars and trains

    private func clearTraffic() {
        for entity in carEntities.values { entity.removeFromParent() }
        carEntities = [:]
        for trailer in trailers.values { trailer.removeFromParent() }
        trailers = [:]
        motorcycleMeshes = []
        tractorMeshes = []
        heavyMeshes = []
        mainRoads = [:]
        vehicleWheels = [:]
        vehicleWheelMeshes = [:]
        for beam in carBeams.values { beam.entity.removeFromParent() }
        carBeams = [:]
        carBeamMaterial = nil
        bikeWheels = [:]
        carSpray.reset()
        clearRoadBits()
        traffic.reset()
        carStretch = nil
        carCheck = 0
        roundabouts = [:]
        removeTrain()
        trainWait = 6
        for gate in gates { for part in gate.parts { part.removeFromParent() } }
        gates = []
        railPieces = []
        railPaths = []
        railCrossings = []
    }

    private func removeTrain() {
        for entity in trainEntities { entity.removeFromParent() }
        trainEntities = []
        train = nil
    }

    /// A vehicle: shaded by the way its faces look, in the light of the time of day. (With the shadows of the sun the table of the other things has no rows for that.)
    private func vehicle(_ mesh: MeshResource) -> ModelEntity? {
        guard let material = shadowShare > 0 ? figureMaterial : objectMaterial else { return nil }
        let entity = ModelEntity(mesh: mesh, materials: [material])
        sceneryRoot.addChild(entity)
        if shadowShare == 0 { registerHaze(entity, kind: .palette) }
        return entity
    }

    private func addWheels(_ wheels: [RoadVehicles.Wheel], to entity: ModelEntity) -> [(entity: ModelEntity, radius: Float)] {
        guard model.settings.turningWheels else { return [] }
        return wheels.compactMap { wheel in
            if vehicleWheelMeshes[wheel.form] == nil { vehicleWheelMeshes[wheel.form] = try? MeshResource.generate(from: [figureDescriptor(RoadVehicles.mesh(of: wheel), name: "wheel")]) }
            guard let mesh = vehicleWheelMeshes[wheel.form], let made = vehicle(mesh) else { return nil }
            made.position = wheel.place
            entity.addChild(made)
            return (made, wheel.radius)
        }
    }

    /// The shine of the lamps in front of a vehicle by night.
    private func addHeadlights(_ places: [SIMD3<Float>], to entity: ModelEntity) {
        guard let environment, NightSky.lamps(sunElevation: environment.sunElevation) > 0.3 else { return }
        if headlightMaterial == nil {
            guard let texture = try? makeTexture(rgba: RoadTraffic.shine(), width: RoadTraffic.shineSize, height: RoadTraffic.shineSize, mipmaps: true, alpha: true) else { return }
            var material = seeThrough(texture)
            material.color.tint = UIColor(red: 1, green: 0.95, blue: 0.82, alpha: 1)
            headlightMaterial = material
        }
        guard let headlightMaterial else { return }
        for place in places {
            let shine = ModelEntity(mesh: .generatePlane(width: 1.5, height: 1.5), materials: [headlightMaterial])
            shine.position = place - SIMD3(0, 0, 0.06)
            shine.components.set(DynamicLightShadowComponent(castsShadow: false))
            entity.addChild(shine)
        }
        // In fog one ball of light around all of them.
        guard let veilMaterial, let first = places.first else { return }
        let ball = ModelEntity(mesh: .generatePlane(width: FogGlow.vehicle, height: FogGlow.vehicle), materials: [veilMaterial])
        ball.position = places.reduce(.zero, +) / Float(places.count) * SIMD3(1, 1, 0) + SIMD3(0, 0, first.z - 0.12)
        ball.components.set(DynamicLightShadowComponent(castsShadow: false))
        entity.addChild(ball)
    }

    private func setClear(_ entity: ModelEntity, _ clear: Float) {
        if clear > 0.995 { entity.components.remove(OpacityComponent.self) } else { entity.components.set(OpacityComponent(opacity: clear)) }
    }

    private func updateCars(dt: Double) {
        let heavy = model.settings.roadGroup
        guard model.settings.cars || model.settings.cyclists || model.settings.motorcycles || model.settings.tractors || heavy.snowPlough || heavy.timberLorry || heavy.coaches, let route, let environment else { return }
        carCheck -= dt
        if carCheck <= 0 {
            carCheck = 0.5
            for j in Array(roundabouts.keys) where osmDetailData[j] == nil { roundabouts[j] = nil }
            for (j, data) in osmDetailData where roundabouts[j] == nil { roundabouts[j] = RoadTraffic.roundabouts(data.streets, route: route) }
            for j in Array(mainRoads.keys) where osmDetailData[j] == nil { mainRoads[j] = nil }
            if heavy.timberLorry || heavy.coaches {
                for (j, data) in osmDetailData where mainRoads[j] == nil { mainRoads[j] = HeavyVehicles.mainRoad(data.streets, route: route, from: Double(j) * OSMDetails.length, to: Double(j + 1) * OSMDetails.length) }
            }
            // (The map has to be there first: a roundabout could be missing.)
            let isKnown = OSMDetails.indices(route: route, from: distance, to: distance + 900).allSatisfy { osmDetailData[$0] != nil }
            carStretch = RoadTraffic.stretch(at: distance, total: route.totalMeters, surfaces: surfaces, roundabouts: roundabouts.values.flatMap { $0 })
            var k = max(Int(distance / Self.chunkLength), 0)
            while chunks[k] != nil { k += 1 }
            carOpen = isKnown ? Double(k) * Self.chunkLength : 0
        }
        let stops = gates.filter { $0.state != .open }.map { $0.crossing.along + 5 }
        // Motorcycles when it is dry and light, tractors by day where there are fields or meadows (below the tree line); neither in winter.
        let isMild = environment.season != .winter, below = Double(rider.position.y) < environment.treeline
        let ridesMotorcycles = model.settings.motorcycles && isMild && environment.sunElevation > -3 && precipitationKind == .none, drivesTractors = model.settings.tractors && isMild && environment.sunElevation > 0 && below
        let ploughs = heavy.snowPlough && HeavyVehicles.ploughs(season: environment.season, precipitation: precipitationKind, altitude: Double(rider.position.y), snowLine: environment.snowLine)
        let hauls = heavy.timberLorry && HeavyVehicles.hauls(sunElevation: environment.sunElevation, precipitation: precipitationKind), tours = heavy.coaches && HeavyVehicles.tours(precipitation: precipitationKind)
        if carStretch != nil {
            let turns = model.settings.turningWheels
            if ridesMotorcycles, motorcycleMeshes.isEmpty { buildAnimalMeshes("motorcycle", into: \.motorcycleMeshes) { (0..<RoadVehicles.looks).map { RoadVehicles.motorcycle(look: $0, wheels: !turns) } } }
            if drivesTractors, tractorMeshes.isEmpty { buildAnimalMeshes("tractor", into: \.tractorMeshes) { (0..<RoadVehicles.looks).map { RoadVehicles.tractor(look: $0, wheels: !turns) } + (0..<RoadVehicles.looks).map { RoadVehicles.trailer(look: $0, wheels: !turns) } } }
            if ploughs || hauls || tours, heavyMeshes.isEmpty { buildAnimalMeshes("heavy", into: \.heavyMeshes) { HeavyVehicles.meshes(wheels: !turns) } }
        }
        traffic.step(dt, rider: distance, stretch: carStretch, open: carOpen, route: route, limit: { [landCover] s in
            let p = route.point(at: s)
            return landCover?.landClass(east: p.x, north: p.y) == .urban ? 13.9 : 22.2
        }, stops: stops, cars: model.settings.cars, bikes: bikeMeshes.count == RoadCyclist.looks && environment.sunElevation > -1 && environment.season != .winter && precipitationKind == .none,
           motorcycles: ridesMotorcycles && motorcycleMeshes.count == RoadVehicles.looks, tractors: drivesTractors && tractorMeshes.count == 2 * RoadVehicles.looks, grade: { s in
            // (They ride towards the start.)
            let a = route.point(at: s - 45), b = route.point(at: s + 5)
            return ((sampler?.height(east: a.x, north: a.y) ?? 0) - (sampler?.height(east: b.x, north: b.y) ?? 0)) / 50
        }, ploughs: ploughs && heavyMeshes.count == HeavyVehicles.meshCount, timber: hauls && heavyMeshes.count == HeavyVehicles.meshCount, coaches: tours && heavyMeshes.count == HeavyVehicles.meshCount, takesLong: { from, to in
            HeavyVehicles.fits(from: from, to: to, route: route, surfaces: surfaces) && HeavyVehicles.isMain(mainRoads.values.reduce(into: Set<Int>()) { $0.formUnion($1) }, from: from, to: to)
        })
        let there = Set(traffic.cars.map(\.number)), keptGround = lastGround
        for number in Array(carEntities.keys) where !there.contains(number) {
            carEntities.removeValue(forKey: number)?.removeFromParent()
            for wheel in bikeWheels.removeValue(forKey: number) ?? [] { hazeTargets[ObjectIdentifier(wheel)] = nil }
            for wheel in vehicleWheels.removeValue(forKey: number) ?? [] { hazeTargets[ObjectIdentifier(wheel.entity)] = nil }
            trailers.removeValue(forKey: number)?.removeFromParent()
        }
        for car in traffic.cars {
            if car.kind == .motorcycle, carEntities[car.number] == nil {
                guard car.look < motorcycleMeshes.count, let made = vehicle(motorcycleMeshes[car.look]) else { continue }
                addHeadlights([RoadVehicles.motorcycleLamp], to: made)
                vehicleWheels[car.number] = addWheels(RoadVehicles.motorcycleWheels, to: made)
                carEntities[car.number] = made
            }
            if car.kind == .tractor, carEntities[car.number] == nil {
                guard tractorMeshes.count == 2 * RoadVehicles.looks, let made = vehicle(tractorMeshes[car.look]), let trailer = vehicle(tractorMeshes[RoadVehicles.looks + car.number % RoadVehicles.looks]) else { continue }
                addHeadlights(RoadVehicles.tractorLamps, to: made)
                vehicleWheels[car.number] = addWheels(RoadVehicles.tractorWheels(look: car.look), to: made) + addWheels(RoadVehicles.trailerWheels, to: trailer)
                carEntities[car.number] = made
                trailers[car.number] = trailer
            }
            if car.kind.isHeavy, carEntities[car.number] == nil {
                guard heavyMeshes.count == HeavyVehicles.meshCount, let made = vehicle(heavyMeshes[HeavyVehicles.meshIndex(car.kind, look: car.look)]) else { continue }
                addHeadlights(HeavyVehicles.lamps(car.kind), to: made)
                vehicleWheels[car.number] = addWheels(HeavyVehicles.wheels(car.kind), to: made)
                carEntities[car.number] = made
                if car.kind == .timber, let trailer = vehicle(heavyMeshes[HeavyVehicles.trailerIndex(look: car.look)]) {
                    vehicleWheels[car.number]? += addWheels(HeavyVehicles.trailerWheels, to: trailer)
                    trailers[car.number] = trailer
                }
            }
            if car.isBike, carEntities[car.number] == nil {
                guard let mesh = bikeMeshes[car.look]?.first, let made = vehicle(mesh), let wheelMesh else { continue }
                bikeWheels[car.number] = [RiderMesh.frontAxle, RiderMesh.rearAxle].compactMap { axle in
                    guard let wheel = vehicle(wheelMesh) else { return nil }
                    wheel.position = axle
                    made.addChild(wheel)
                    return wheel
                }
                carEntities[car.number] = made
            }
            if carEntities[car.number] == nil {
                if carMeshes[car.look] == nil { carMeshes[car.look] = try? MeshResource.generate(from: [figureDescriptor(RoadTraffic.mesh(look: car.look, wheels: !model.settings.turningWheels), name: "car \(car.look)")]) }
                guard let mesh = carMeshes[car.look], let made = vehicle(mesh) else { continue }
                addHeadlights(RoadTraffic.lamps(look: car.look), to: made)
                if model.settings.turningWheels {
                    if carWheelMesh == nil { carWheelMesh = try? MeshResource.generate(from: [figureDescriptor(RoadTraffic.wheel(), name: "car wheel")]) }
                    if let carWheelMesh {
                        bikeWheels[car.number] = RoadTraffic.wheelPlaces(look: car.look).compactMap { place in
                            guard let wheel = vehicle(carWheelMesh) else { return nil }
                            wheel.position = place
                            made.addChild(wheel)
                            return wheel
                        }
                    }
                }
                carEntities[car.number] = made
            }
            guard let entity = carEntities[car.number] else { continue }
            // (A cyclist keeps to the edge.)
            func pose(at s: Double, length: Double) -> (position: SIMD3<Float>, orientation: simd_quatf) {
                let half = surfaces.width(at: s) / 2, t = route.tangent(at: s), p = route.point(at: s) - SIMD2(t.y, -t.x) * (car.isBike ? half - 0.75 : half / 2)
                let front = laneHeight(route: route, at: s - length / 2, oncoming: true), back = laneHeight(route: route, at: s + length / 2, oncoming: true)
                return (SIMD3(Float(p.x), Float((front + back) / 2 + surfaces.lift(at: s)), Float(-p.y)),
                        simd_quatf(angle: atan2(Float(t.x), Float(-t.y)), axis: [0, 1, 0]) * simd_quatf(angle: Float(atan2(front - back, length)), axis: [1, 0, 0]))
            }
            // (Long ones stand with both axles in the middle of the lane.)
            func pose(at s: Double, wheelbase: Double) -> (position: SIMD3<Float>, orientation: simd_quatf) {
                HeavyVehicles.pose(HeavyVehicles.axles(along: s, wheelbase: wheelbase, route: route, surfaces: surfaces), front: laneHeight(route: route, at: s - wheelbase / 2, oncoming: true) + surfaces.lift(at: s), back: laneHeight(route: route, at: s + wheelbase / 2, oncoming: true) + surfaces.lift(at: s))
            }
            let place = car.kind.isHeavy ? pose(at: car.along, wheelbase: HeavyVehicles.wheelbase(car.kind)) : pose(at: car.along, length: 2.6)
            entity.position = place.position
            entity.orientation = place.orientation
            if car.kind == .motorcycle {
                entity.orientation = place.orientation * RoadVehicles.lean(route: route, along: car.along, speed: car.speed)
            }
            if let trailer = trailers[car.number] {
                let behind = car.kind.isHeavy ? pose(at: car.along + HeavyVehicles.trailer, wheelbase: HeavyVehicles.trailerWheelbase) : pose(at: car.along + RoadVehicles.trailer, length: 2)
                trailer.position = behind.position
                trailer.orientation = behind.orientation
                setClear(trailer, car.clear)
            }
            setClear(entity, car.clear)
            for wheel in vehicleWheels[car.number] ?? [] {
                wheel.entity.orientation = simd_quatf(angle: Float((car.along / Double(wheel.radius)).truncatingRemainder(dividingBy: 2 * .pi)), axis: [1, 0, 0])
            }
            if car.kind == .car, let wheels = bikeWheels[car.number] {
                let spin = simd_quatf(angle: Float((car.along / Double(RoadTraffic.wheelRadius)).truncatingRemainder(dividingBy: 2 * .pi)), axis: [1, 0, 0])
                for wheel in wheels { wheel.orientation = spin }
            }
            if car.isBike, let frames = bikeMeshes[car.look], frames.count == RoadCyclist.frames {
                let frame = frames[RoadCyclist.frame(turns: car.turns)]
                if entity.model?.mesh !== frame { entity.model?.mesh = frame }
                let spin = simd_quatf(angle: Float((car.along / Double(RiderMesh.wheelRadius)).truncatingRemainder(dividingBy: 2 * .pi)), axis: [1, 0, 0])
                for wheel in bikeWheels[car.number] ?? [] { wheel.orientation = spin }
            }
        }
        updateCarBeams(route: route)
        lastGround = keptGround
        updateCarSpray(dt: dt)
        if bikeMeshes.isEmpty, model.settings.cyclists, carStretch != nil { buildCyclists() }
    }

    /// The light of the cars on the road in front of them, by night and in tunnels. The surface stays for some metres and the picture slides on it.
    private func updateCarBeams(route: LocalRoute) {
        let lamps = environment.map { NightSky.lamps(sunElevation: $0.sunElevation) } ?? 0
        let isOn = model.settings.carBeams && model.settings.nightLights && (lamps > 0.01 || tunnelDark > 0.5)
        let lit = isOn ? traffic.cars.filter { ($0.kind == .car || $0.kind.isHeavy) && carEntities[$0.number] != nil && CarLight.clear(ahead: $0.along - distance) > 0.01 } : [], numbers = Set(lit.map(\.number))
        for number in Array(carBeams.keys) where !numbers.contains(number) { carBeams.removeValue(forKey: number)?.entity.removeFromParent() }
        guard !lit.isEmpty, let sampler else { return }
        if carBeamMaterial == nil, let texture = try? makeTexture(rgba: CarLight.pixels(), width: BikeLight.columns, height: BikeLight.rows, mipmaps: true, alpha: true) {
            carBeamMaterial = seeThrough(texture)
            carBeamMaterial?.color.tint = UIColor(red: 1, green: 0.95, blue: 0.84, alpha: 1)
        }
        guard var material = carBeamMaterial else { return }
        var isBuilt = false
        for car in lit {
            let front = car.along - CarLight.start - (car.kind.isHeavy ? car.front - 2.2 : 0)
            // (One new surface in a frame at most.)
            if carBeams[car.number].map({ front > $0.start || front < $0.start - CarLight.spare || $0.tiles != tilesArrived }) ?? true, !isBuilt {
                isBuilt = true
                let mesh = CarLight.mesh(from: front, route: route, surfaces: surfaces, levels: roadLevels) { sampler.height(east: $0, north: $1) }
                guard !mesh.isEmpty, let resource = try? MeshResource.generate(from: [descriptor(mesh, name: "car beam")]) else { continue }
                let entity = carBeams[car.number]?.entity ?? ModelEntity()
                entity.model = ModelComponent(mesh: resource, materials: [material])
                entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                if entity.parent == nil { sceneryRoot.addChild(entity) }
                carBeams[car.number] = (entity, front, tilesArrived)
            }
            guard let beam = carBeams[car.number] else { continue }
            material.textureCoordinateTransform = .init(offset: SIMD2(0, Float((beam.start - front) / CarLight.reach)))
            beam.entity.model?.materials = [material]
            // (By day only when the car is in a tunnel and the rider too, coming up with the darkness.)
            let share = lamps > 0.99 ? 1 : max(lamps, min(max(Float(tunnelDark) * 2 - 1, 0), 1) * CarLight.inTunnel(along: car.along) { roadLevels.resolve(at: $0, ground: 0).mode == .tunnel })
            setClear(beam.entity, car.clear * CarLight.clear(ahead: car.along - distance) * share)
        }
    }

    /// The legs of the cyclists in all colours: on another thread, one after the other, before the first one comes.
    private func buildCyclists() {
        guard !bikesBuilding else { return }
        bikesBuilding = true
        let started = generation
        Task {
            var made: [Int: [MeshResource]] = [:]
            for look in 0..<RoadCyclist.looks {
                let frames = await Task.detached(priority: .utility) { (0..<RoadCyclist.frames).map { RoadCyclist.mesh(frame: $0, look: look) } }.value
                for frame in frames {
                    guard started == generation else { break }
                    if let mesh = try? await MeshResource(from: [figureDescriptor(frame, name: "cyclist \(look)")]) { made[look, default: []].append(mesh) }
                }
            }
            bikesBuilding = false
            if started == generation { bikeMeshes = made }
        }
    }

    /// Water behind the wheels of the nearest car on a wet road, snow where some lies.
    private func updateCarSpray(dt: Double) {
        carSpray.advance(dt)
        // The plough throws the snow from the end of its blade to the edge of the road.
        if tunnelDark < 0.5, let plough = traffic.cars.first(where: { $0.kind == .plough && $0.along > distance - 25 && $0.along < distance + 170 }), let entity = carEntities[plough.number], roadLevels.resolve(at: plough.along, ground: 0).mode != .tunnel {
            carSpray.roll(.carSnow, meters: plough.speed * dt, speed: plough.speed, at: entity.position + entity.orientation.act(HeavyVehicles.throwPlace), forward: entity.orientation.act(HeavyVehicles.throwWay) * 0.8)
            return
        }
        guard model.settings.carSpray, tunnelDark < 0.5, let environment,
              let car = traffic.cars.filter({ $0.kind == .car && $0.along > distance - 25 && $0.along < distance + 130 }).min(by: { abs($0.along - distance - 10) < abs($1.along - distance - 10) }), let entity = carEntities[car.number] else { return }
        // (By the height of the car, not of the rider. No car throws anything up in a tunnel.)
        let inTunnel = roadLevels.resolve(at: car.along, ground: 0).mode == .tunnel
        guard !inTunnel, let kind = GroundPuffKind.ofCar(lies: Double(entity.position.y) > environment.snowLine, precipitation: precipitationKind) else { return }
        spraySide = -spraySide
        carSpray.roll(kind, meters: car.speed * dt, speed: car.speed, at: entity.position + entity.orientation.act(SIMD3(spraySide * Float.random(in: 0.3...0.75), 0.05, 1.7)), forward: entity.orientation.act(SIMD3(0, 0, -1)) * 0.5)
    }

    // MARK: Drifting snow and whirling leaves

    private func clearRoadBits() {
        for entity in driftEntities + whirlEntities { entity.removeFromParent() }
        driftEntities = []
        whirlEntities = []
        driftMaterials = []
        whirlMaterials = []
        drift.reset()
        whirl.reset()
        driftCheck = 0
        whirlCheck = 0
    }

    private func updateDrift(dt: Double) {
        guard model.settings.snowDrift, let route, let environment, let frame else { return }
        driftCheck -= dt
        if driftCheck <= 0 {
            driftCheck = 0.7
            let p = route.point(at: distance + 15), land = landCover?.landClass(east: p.x, north: p.y) ?? .unknown
            driftOpen = land != .forest && land != .urban && tunnelDark < 0.1
        }
        let amount = SnowDrift.amount(altitude: lastGround, snowLine: environment.snowLine, treeline: SeasonRules.treeline(latitude: frame.origin.latitude), precipitation: precipitationKind, isOpen: driftOpen)
        guard amount > 0 || drift.streaks.contains(where: \.isAlive) else { return }
        drift.step(dt, rider: distance, amount: amount)
        if driftMaterials.isEmpty {
            guard let texture = try? makeTexture(rgba: SnowDrift.pixels(light: SunLight.unlitFactor(elevation: environment.sunElevation)), width: SnowDrift.columns, height: SnowDrift.rows, mipmaps: true, alpha: true) else { return }
            driftMaterials = (1...10).map { step in
                var material = seeThrough(texture)
                material.blending = .transparent(opacity: .init(floatLiteral: Float(step) / 10 * 0.85))
                return material
            }
        }
        while driftEntities.count < drift.streaks.count {
            let entity = ModelEntity(mesh: .generatePlane(width: 1, depth: 1))
            entity.components.set(DynamicLightShadowComponent(castsShadow: false))
            entity.isEnabled = false
            root.addChild(entity)
            driftEntities.append(entity)
        }
        let keptGround = lastGround
        for (streak, entity) in zip(drift.streaks, driftEntities) {
            let step = Int((streak.opacity * 10).rounded())
            guard step > 0, streak.along > 0, streak.along < route.totalMeters else { if entity.isEnabled { entity.isEnabled = false }; continue }
            let t = route.tangent(at: streak.along), across = SIMD2(t.y, -t.x), way = simd_normalize(across + t * SnowDrift.slant)
            func ground(_ back: Double) -> SIMD3<Float> {
                let p = route.point(at: streak.along) + across * streak.across + way * back
                return SIMD3(Float(p.x), Float(roadHeight(east: p.x, north: p.y, at: streak.along)), Float(-p.y))
            }
            // (Along the wind, on the slope of the ground.)
            let half = Double(streak.length) / 2, a = ground(-half), b = ground(half), run = simd_normalize(b - a)
            entity.position = (a + b) / 2 + SIMD3(0, streak.up + Float(surfaces.lift(at: streak.along)), 0)
            let right = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), run))
            entity.orientation = simd_quatf(simd_float3x3(run, simd_cross(right, run) * -1, simd_cross(run, simd_cross(right, run) * -1)))
            entity.scale = SIMD3(streak.length, 1, streak.width)
            entity.model?.materials = [driftMaterials[min(step, 10) - 1]]
            if !entity.isEnabled { entity.isEnabled = true }
        }
        lastGround = keptGround
    }

    private func updateWhirl(meters: Double, dt: Double) {
        guard model.settings.leafWhirl, let environment, environment.season == .autumn, model.sport == .cycling else { return }
        whirlCheck -= dt
        if whirlCheck <= 0 {
            whirlCheck = 0.3
            whirlTrees = leafTrees.values.joined().count { LeafWhirl.isNear($0.foot, rider.position) }
        }
        let wheel = rider.position + rider.orientation.act(SIMD3(0, 0, RiderMesh.rearAxle.z))
        whirl.step(dt, meters: meters, speed: model.speedKmh / 3.6, amount: tunnelDark > 0.1 ? 0 : LeafWhirl.amount(season: .autumn, precipitation: precipitationKind, trees: whirlTrees), wheel: wheel, forward: rider.orientation.act(SIMD3(0, 0, -1)))
        guard !whirl.leaves.isEmpty else { return }
        if whirlMaterials.isEmpty {
            let table = colourTable(environment)
            whirlMaterials = LeafWhirl.colours.map { index in
                var material = UnlitMaterial(color: UIColor(red: CGFloat(table[index * 4]) / 255, green: CGFloat(table[index * 4 + 1]) / 255, blue: CGFloat(table[index * 4 + 2]) / 255, alpha: 1))
                material.faceCulling = .none
                return material
            }
        }
        while whirlEntities.count < whirl.leaves.count {
            let entity = ModelEntity(mesh: .generatePlane(width: 1, depth: 0.7))
            entity.components.set(DynamicLightShadowComponent(castsShadow: false))
            root.addChild(entity)
            whirlEntities.append(entity)
        }
        for (leaf, entity) in zip(whirl.leaves, whirlEntities) {
            if entity.isEnabled != leaf.isAlive { entity.isEnabled = leaf.isAlive }
            guard leaf.isAlive else { continue }
            entity.position = leaf.position
            entity.orientation = leaf.orientation
            entity.scale = SIMD3(repeating: max(leaf.size, 0.001))
            entity.model?.materials = [whirlMaterials[leaf.colour]]
        }
    }

    /// Joins the tracks of the pieces of the map around the rider, on another thread.
    private func updateTracks() {
        guard let route, let sampler, !railBuilding else { return }
        let pieces = Set(OSMDetails.indices(route: route, from: distance - 1500, to: distance + 3000).filter { osmDetailData[$0] != nil })
        guard pieces != railPieces else { return }
        railPieces = pieces
        let data = pieces.sorted().compactMap { osmDetailData[$0] }, lines = data.flatMap(\.railways), tunnels = data.flatMap(\.tunnels), bridges = data.flatMap(\.bridges)
        guard !lines.isEmpty else { (railPaths, railCrossings) = ([], []); return }
        railBuilding = true
        let serial = courseSerial
        Task {
            let found = await Task.detached(priority: .utility) {
                (RailTraffic.paths(railways: lines, route: route, tunnels: tunnels, bridges: bridges) { sampler.height(east: $0, north: $1) }, LevelCrossingMesh.crossings(railways: lines, route: route))
            }.value
            railBuilding = false
            guard serial == courseSerial else { return }
            (railPaths, railCrossings) = found
        }
    }

    /// Barriers at the crossings near the rider that the fine terrain is there for.
    private func updateGates() {
        guard let route, let sampler else { return }
        for k in gates.indices.reversed() where abs(gates[k].crossing.along - distance) > 1700 { for part in gates.remove(at: k).parts { part.removeFromParent() } }
        for crossing in railCrossings where !gates.contains(where: { abs($0.crossing.along - crossing.along) < 40 }) && crossing.along > distance - 300 && crossing.along < distance + 1400 && !surfaces.isPath(at: crossing.along) {
            let width = surfaces.width(at: crossing.along), arms = CrossingGate.arms(crossing, route: route, roadWidth: width) { sampler.nearHeight(east: $0, north: $1) }
            guard arms.count == 2, let post = try? MeshResource.generate(from: [figureDescriptor(CrossingGate.postMesh(), name: "barrier post")]),
                  let pole = try? MeshResource.generate(from: [figureDescriptor(CrossingGate.armMesh(length: arms[0].length), name: "barrier")]) else { continue }
            var gate = Gate(crossing: crossing, parts: [], arms: [], lamps: [])
            for arm in arms {
                guard let foot = vehicle(post), let entity = vehicle(pole) else { continue }
                foot.position = arm.foot
                entity.position = CrossingGate.pivotPlace(arm)
                entity.orientation = CrossingGate.turn(arm, closed: 0)
                gate.parts += [foot, entity]
                gate.arms.append((entity, arm))
            }
            let red = UnlitMaterial(color: UIColor(red: 1, green: 0.12, blue: 0.08, alpha: 1))
            for place in LevelCrossingMesh.lamps(crossing, route: route, roadWidth: width, heightAt: { sampler.nearHeight(east: $0, north: $1) }) {
                let lamp = ModelEntity(mesh: .generatePlane(width: 0.17, height: 0.17, cornerRadius: 0.085), materials: [red])
                lamp.position = place.position
                lamp.orientation = simd_quatf(angle: place.yaw, axis: [0, 1, 0])
                lamp.isEnabled = false
                sceneryRoot.addChild(lamp)
                gate.parts.append(lamp)
                gate.lamps.append(lamp)
            }
            gates.append(gate)
        }
    }

    private func updateTrains(dt: Double) {
        guard model.settings.trains, let route, let sampler else { return }
        trainCheck -= dt
        trainWait -= dt
        if trainCheck <= 0 {
            trainCheck = 1
            updateTracks()
            updateGates()
            if train == nil, trainWait <= 0, !railPaths.isEmpty {
                trainCount += 1
                // (By turns in both directions, and on both tracks of a line with two.)
                let path = railPaths[trainCount % railPaths.count]
                train = RailTraffic.train(on: path, isBack: trainCount / railPaths.count % 2 == 1, route: route, distance: distance, riderSpeed: model.speedKmh / 3.6)
                trainTime = 0
                if train != nil, trainMeshes == nil, let first = try? MeshResource.generate(from: [figureDescriptor(RailTraffic.mesh(isFirst: true), name: "cab car")]),
                   let other = try? MeshResource.generate(from: [figureDescriptor(RailTraffic.mesh(isFirst: false), name: "carriage")]) { trainMeshes = (first, other) }
                if train != nil, let trainMeshes {
                    trainEntities = (0..<RailTraffic.carriages).compactMap { k in
                        let isEnd = k == 0 || k == RailTraffic.carriages - 1, entity = vehicle(isEnd ? trainMeshes.first : trainMeshes.other)
                        if k == 0, let entity { addHeadlights(RailTraffic.lamps, to: entity) }
                        entity?.isEnabled = false
                        return entity
                    }
                }
            }
        }
        if let train {
            trainTime += dt
            for (k, entity) in trainEntities.enumerated() {
                let pose = RailTraffic.pose(train, carriage: k, at: trainTime) { sampler.height(east: $0, north: $1) }
                let shows = (pose?.clear ?? 0) > 0.005
                if entity.isEnabled != shows { entity.isEnabled = shows }
                guard shows, let pose else { continue }
                entity.position = pose.position
                entity.orientation = pose.orientation
                setClear(entity, pose.clear)
            }
            if train.isGone(at: trainTime) {
                removeTrain()
                trainWait = 45
            }
        }
        for k in gates.indices {
            var state = CrossingGate.State.open
            if let train, let place = train.path.nearest(to: gates[k].crossing.position, within: 12) {
                let passing = train.passes(place, at: trainTime)
                state = CrossingGate.state(front: passing.front, end: passing.end)
            }
            if state != gates[k].state {
                gates[k].state = state
                for (entity, arm) in gates[k].arms { entity.orientation = CrossingGate.turn(arm, closed: state.closed) }
            }
            let shining = CrossingGate.light(time: trainTime)
            for (n, lamp) in gates[k].lamps.enumerated() {
                let on = state.isBlinking && n % 2 == shining
                if lamp.isEnabled != on { lamp.isEnabled = on }
            }
        }
    }

    // MARK: Hikers, marmots and chamois

    private func clearTrailLife() {
        for entity in hikerEntities.values.joined() { entity.removeFromParent() }
        hikerEntities = [:]
        hikerSides = [:]
        for dog in dogs.values { dog.removeFromParent() }
        dogs = [:]
        walkers.reset()
        for k in Array(alpine.keys) { removeAlpine(k) }
        alpineCheck = 0
    }

    private func removeAlpine(_ k: Int) {
        for one in alpine.removeValue(forKey: k) ?? [] {
            one.body.removeFromParent()
            if let head = one.head { hazeTargets[ObjectIdentifier(head)] = nil }          // (it still has a parent)
        }
    }

    /// The frames of all looks: on another thread, one after the other, before the first hiker comes.
    private func buildHikers() {
        guard !hikersBuilding else { return }
        hikersBuilding = true
        let started = generation
        Task {
            var made: [Int: [MeshResource]] = [:]
            for look in 0..<TrailWalkers.looks {
                let frames = await Task.detached(priority: .utility) { (0...HikerMesh.frames).map { HikerMesh.build(phase: $0 == HikerMesh.frames ? nil : Double($0) / Double(HikerMesh.frames), look: look) } }.value
                for frame in frames {
                    guard started == generation else { break }
                    if let mesh = try? await MeshResource(from: [figureDescriptor(frame, name: "hiker \(look)")]) { made[look, default: []].append(mesh) }
                }
            }
            hikersBuilding = false
            if started == generation { hikerMeshes = made }
        }
    }

    /// Whether hikers can be at a place of the ride: a path on the ground, not planks, stairs, a bridge or a tunnel.
    private func isTrail(_ s: Double, route: LocalRoute) -> Bool {
        guard s > 0, s < route.totalMeters, TrailWalkers.walk(on: surfaces.surface(at: s)) else { return false }
        let p = route.point(at: s), ground = groundHeight(east: p.x, north: p.y)
        return roadLevels.resolve(at: s, ground: ground).mode == .ground && !detailClimbs.values.joined().contains { $0.lift(at: s) > 0.01 }
    }

    private func updateHikers(dt: Double) {
        guard model.settings.hikers, let route, let environment else { return }
        let keptGround = lastGround
        defer { lastGround = keptGround }
        if hikerMeshes.isEmpty, environment.season != .winter, isTrail(distance, route: route) || isTrail(distance + 200, route: route) {
            buildHikers()
            if model.settings.dogs, dogMeshes.isEmpty { buildAnimalMeshes("dog", into: \.dogMeshes) { (0..<TrailDog.looks).flatMap { look in (0..<TrailDog.frames).map { TrailDog.mesh(frame: $0, look: look) } } } }
        }
        let dogsReady = !model.settings.dogs || dogMeshes.count == TrailDog.looks * TrailDog.frames
        var k = max(Int(distance / Self.chunkLength), 0)
        while chunks[k] != nil { k += 1 }
        walkers.step(dt, rider: distance, total: route.totalMeters, open: Double(k) * Self.chunkLength,
                     areOut: hikerMeshes.count == TrailWalkers.looks && dogsReady && environment.season != .winter && TrailWalkers.areOut(sunElevation: environment.sunElevation, precipitation: model.settings.weather.precipitation)) { self.isTrail($0, route: route) }
        let there = Set(walkers.groups.map(\.number))
        for number in Array(hikerEntities.keys) where !there.contains(number) {
            for entity in hikerEntities.removeValue(forKey: number) ?? [] { entity.removeFromParent() }
            hikerSides[number] = nil
            dogs.removeValue(forKey: number)?.removeFromParent()
        }
        for group in walkers.groups {
            if hikerEntities[group.number] == nil {
                hikerEntities[group.number] = (0..<group.count).compactMap { n in hikerMeshes[(group.look + n) % TrailWalkers.looks]?.last.flatMap { vehicle($0) } }
            }
            // They step to the side where the ground is more level. (To the right: 1.)
            if group.aside == 0 { hikerSides[group.number] = nil } else if hikerSides[group.number] == nil {
                let t = route.tangent(at: group.along), p = route.point(at: group.along), out = surfaces.width(at: group.along) / 2 + 0.65, middle = groundHeight(east: p.x, north: p.y)
                func step(_ side: Double) -> Double {
                    let q = p + SIMD2(t.y, -t.x) * side * out
                    return abs(groundHeight(east: q.x, north: q.y) - middle) + (landCover?.landClass(east: q.x, north: q.y) == .water ? 5 : 0)
                }
                hikerSides[group.number] = step(1) < step(-1) - 0.05 ? 1 : -1
            }
            let side = hikerSides[group.number] ?? 0
            for (n, entity) in (hikerEntities[group.number] ?? []).enumerated() {
                guard let frames = hikerMeshes[(group.look + n) % TrailWalkers.looks], frames.count == HikerMesh.frames + 1 else { continue }
                let s = min(group.place(n), route.totalMeters), half = surfaces.width(at: s) / 2, t = route.tangent(at: s), gait = TrailWalkers.gait(group, halfWidth: half)
                let place = route.point(at: s) + SIMD2(t.y, -t.x) * side * TrailWalkers.offset(group, halfWidth: half)
                let height = groundHeight(east: place.x, north: place.y) + surfaces.lift(at: s) * (1 - group.aside)
                    - (group.aside > 0 ? surfaces.trench(route: route, east: place.x, north: place.y) * group.aside : 0)
                entity.position = SIMD3(Float(place.x), Float(height), Float(-place.y))
                // (They come towards the rider; the right of the rider is their left.)
                entity.orientation = simd_quatf(angle: atan2(Float(t.x), Float(-t.y)) + Float(side * gait.turn), axis: [0, 1, 0])
                var frame = HikerMesh.frames
                if let strides = gait.strides {
                    let phase = strides + Double(n) * 0.37
                    frame = min(Int((phase - phase.rounded(.down)) * Double(HikerMesh.frames)), HikerMesh.frames - 1)
                }
                if entity.model?.mesh !== frames[frame] { entity.model?.mesh = frames[frame] }
                setClear(entity, group.clear)
            }
            guard model.settings.dogs, dogsReady, TrailDog.has(group) else { continue }
            if dogs[group.number] == nil { dogs[group.number] = vehicle(dogMeshes[TrailDog.look(group) * TrailDog.frames]) }
            guard let dog = dogs[group.number] else { continue }
            let ahead = min(max(group.along - 1.7, 0), route.totalMeters), half = surfaces.width(at: ahead) / 2, pose = TrailDog.pose(group, halfWidth: half), t = route.tangent(at: ahead)
            let place = route.point(at: ahead) + SIMD2(t.y, -t.x) * (side * TrailWalkers.offset(group, halfWidth: half) - pose.across)
            dog.position = SIMD3(Float(place.x), Float(groundHeight(east: place.x, north: place.y) + surfaces.lift(at: ahead) * (1 - group.aside) - (group.aside > 0 ? surfaces.trench(route: route, east: place.x, north: place.y) * group.aside : 0)), Float(-place.y))
            dog.orientation = simd_quatf(angle: atan2(Float(t.x), Float(-t.y)) + Float(group.aside > 0 ? side * pose.turn : -pose.turn), axis: [0, 1, 0])
            let mesh = dogMeshes[TrailDog.look(group) * TrailDog.frames + pose.frame]
            if dog.model?.mesh !== mesh { dog.model?.mesh = mesh }
            setClear(dog, group.clear)
        }
    }

    private func updateAlpineAnimals(dt: Double) {
        guard model.settings.alpineAnimals || model.settings.deer, let route, let sampler, let environment, let landCover, let frame else { return }
        alpineClock += dt
        alpineCheck -= dt
        // (The drawn ground lies lower than the data beside a road, and becomes finer when the rider comes nearer.)
        func drawnGround(_ east: Double, _ north: Double) -> Double? { sampler.nearHeight(east: east, north: north).map { $0 - surfaces.trench(route: route, east: east, north: north) } }
        if alpineCheck <= 0 {
            alpineCheck = 1
            let pieces = AlpineAnimals.pieces(at: distance, total: route.totalMeters), treeline = SeasonRules.treeline(latitude: frame.origin.latitude)
            for k in Array(alpine.keys) where !pieces.contains(k) { removeAlpine(k) }
            for k in pieces where alpine[k] == nil {
                // (The map has to be there first: they would stand in a lake or in a wood.)
                let middle = min((Double(k) + 0.5) * AlpineAnimals.length, route.totalMeters)
                guard case .loaded? = osmStatus[OSMWindows.index(atDistance: middle, route: route)], osmDetailData[Int(middle / OSMDetails.length)] != nil else { continue }
                guard let high = !model.settings.alpineAnimals ? [] : AlpineAnimals.animals(piece: k, route: route, season: environment.season, isDay: environment.sunElevation > -3, treeline: treeline, isOpen: { [.meadow, .scrub, .scree, .rock, .unknown].contains(landCover.landClass(east: $0, north: $1)) },
                                                          heightAt: drawnGround),
                      let deer = !model.settings.deer || !RoeDeer.areOut(sunElevation: environment.sunElevation) ? [] : RoeDeer.animals(piece: k, route: route, treeline: treeline, isMeadow: { [.meadow, .farmland].contains(landCover.landClass(east: $0, north: $1)) },
                                                                                                                                      isWood: { landCover.landClass(east: $0, north: $1) == .forest }, heightAt: drawnGround) else { continue }
                // (Not among the cows.)
                let cattle = herds.values.joined().map(\.foot), animals = high + deer.filter { one in !cattle.contains { simd_distance($0, one.foot) < 35 } }
                if !animals.isEmpty, alpineMeshes.isEmpty {
                    buildAnimalMeshes("mountain animal", into: \.alpineMeshes) { [AlpineAnimals.marmotMesh(isUpright: false), AlpineAnimals.marmotMesh(isUpright: true), AlpineAnimals.chamoisBody(), AlpineAnimals.chamoisHead(),
                                    RoeDeer.body(), RoeDeer.head(isBuck: false), RoeDeer.head(isBuck: true)] }
                }
                guard animals.isEmpty || alpineMeshes.count == 7 else { return }
                alpine[k] = animals.compactMap { animal in
                    guard let body = vehicle(alpineMeshes[animal.kind == .marmot ? 0 : animal.kind == .chamois ? 2 : 4]) else { return nil }
                    body.position = animal.foot
                    body.isEnabled = false
                    var head: ModelEntity?
                    if animal.kind != .marmot {
                        head = vehicle(alpineMeshes[animal.kind == .chamois ? 3 : animal.kind == .doe ? 5 : 6])
                        head?.position = animal.kind == .chamois ? AlpineAnimals.neck : RoeDeer.neck
                        if let head { body.addChild(head) }
                    }
                    return AlpineOne(body: body, head: head, animal: animal)
                }
            }
        }
        let place = rider.position(relativeTo: sceneryRoot), readsGround = alpineCheck == 1
        for k in alpine.keys {
            for n in alpine[k]!.indices {
                if readsGround, let h = drawnGround(Double(alpine[k]![n].animal.foot.x), Double(-alpine[k]![n].animal.foot.z)) { alpine[k]![n].animal.foot.y = Float(h) }
                let one = alpine[k]![n], away = simd_distance(SIMD2(one.animal.foot.x, one.animal.foot.z), SIMD2(place.x, place.z)), pose = AlpineAnimals.pose(one.animal, time: alpineClock, away: away)
                let shows = pose.clear > 0.005 && pose.up > 0.005
                if one.body.isEnabled != shows { one.body.isEnabled = shows }
                guard shows else { continue }
                setClear(one.body, pose.clear)
                one.body.orientation = simd_quatf(angle: pose.turn, axis: [0, 1, 0])
                one.body.position = one.animal.foot
                if let head = one.head { head.orientation = simd_quatf(angle: (one.animal.kind == .chamois ? AlpineAnimals.graze : RoeDeer.graze) * (1 - pose.head), axis: [1, 0, 0]); continue }
                // A marmot rises and drops on its feet, and goes down into its burrow.
                let rise = min(max(one.rise + Float(pose.isUpright ? dt : -dt) * 4, 0), 1), isUp = rise > 0.5
                alpine[k]![n].rise = rise
                if isUp != one.isUp {
                    alpine[k]![n].isUp = isUp
                    one.body.model?.mesh = alpineMeshes[isUp ? 1 : 0]
                }
                one.body.scale = SIMD3(1, isUp ? 0.55 + 0.9 * (rise - 0.5) : 1 + 0.6 * rise, 1)
                one.body.position = one.animal.foot - SIMD3(0, (1 - pose.up) * 0.95, 0)
            }
        }
    }

    /// Made on another thread before the first of the animals comes; until then none is placed.
    private func buildAnimalMeshes(_ name: String, into meshes: ReferenceWritableKeyPath<PlaygroundScene, [MeshResource]>, make: @escaping @Sendable () -> [MeshData]) {
        guard animalMeshesBuilding.insert(name).inserted else { return }
        let started = generation, shaper = shaper
        Task {
            let orders = await Task.detached(priority: .utility) { make().enumerated().map { MeshShaper.Order(mesh: $1, name: "\(name) \($0)", isFigure: true) } }.value
            let shaped = await shaper.make(orders), made = orders.compactMap { shaped[$0.name] }
            animalMeshesBuilding.remove(name)
            if started == generation { self[keyPath: meshes] = made }
        }
    }

    // MARK: Things of the way, made ahead of time

    /// Makes the small meshes and pictures of what comes along on the way: each used to hold up the ride for 2 to 10 ms when the first car, herd or boat came.
    /// What is not there yet when it is needed is made on the spot.
    private func prepareThings() {
        guard let environment else { return }
        let started = generation, shaper = shaper, settings = model.settings, light = SunLight.unlitFactor(elevation: environment.sunElevation)
        Task {
            let made = await shaper.make(await Task.detached(priority: .utility) { Self.things(settings) }.value)
            guard started == generation else { return }
            if herdMeshes.isEmpty {
                let all = (0..<HerdLife.looks).compactMap { look in
                    made["body \(look)"].flatMap { body in made["head \(look)"].flatMap { head in made["leg \(look)"].map { (body: body, head: head, leg: $0) } } }
                }
                if all.count == HerdLife.looks { herdMeshes = all }
            }
            for look in 0..<RoadTraffic.looks where carMeshes[look] == nil { carMeshes[look] = made["car \(look)"] }
            for (n, wheel) in Self.wheels.enumerated() where vehicleWheelMeshes[wheel] == nil { vehicleWheelMeshes[wheel] = made["wheel \(n)"] }
            carWheelMesh = carWheelMesh ?? made["car wheel"]
            birdMesh = birdMesh ?? made["bird"]
            if trainMeshes == nil, let first = made["cab car"], let other = made["carriage"] { trainMeshes = (first, other) }
            if gliderMeshes.isEmpty {
                let all = (0..<Paragliders.looks).compactMap { made["paraglider \($0)"] }
                if all.count == Paragliders.looks { gliderMeshes = all }
            }
            for name in ["sloop", "rowing boat", "oar 1", "oar -1"] where boatMeshes[name] == nil { boatMeshes[name] = made[name] }
            if puffTexture == nil {
                let pixels = await Task.detached(priority: .utility) { GroundPuffs.texture() }.value, texture = try? await loadTexture(rgba: pixels, width: 64, height: 64, mipmaps: true, alpha: true)
                puffTexture = puffTexture ?? texture
            }
            if settings.boats, settings.boatWakes {
                let pixels = await Task.detached(priority: .utility) { BoatWake.pixels(light: light) }.value
                let texture = try? await loadTexture(rgba: pixels, width: BoatWake.columns, height: BoatWake.rows, mipmaps: true, alpha: true)
                if started == generation, wakeMaterial == nil, let texture { wakeMaterial = seeThrough(texture) }
            }
        }
    }

    /// The wheels of the big vehicles and the motorcycles, one of each form.
    nonisolated private static let wheels = Array(Set((RoadVehicles.motorcycleWheels + (0..<RoadVehicles.looks).flatMap { RoadVehicles.tractorWheels(look: $0) } + RoadVehicles.trailerWheels
        + [RoadTraffic.Kind.plough, .timber, .coach].flatMap { HeavyVehicles.wheels($0) } + HeavyVehicles.trailerWheels).map(\.form)))

    nonisolated private static func things(_ settings: PlaygroundModel.Settings) -> [MeshShaper.Order] {
        var orders: [MeshShaper.Order] = [.init(mesh: BirdFlight.mesh(), name: "bird")]
        func add(_ name: String, _ mesh: MeshData) { orders.append(.init(mesh: mesh, name: name, isFigure: true)) }
        for look in 0..<HerdLife.looks {
            let parts = HerdLife.meshes(look: look)
            for (name, mesh) in [("body", parts.body), ("head", parts.head), ("leg", parts.leg)] { orders.append(.init(mesh: mesh, name: "\(name) \(look)", shaded: true, receives: true)) }
        }
        if settings.cars {
            for look in 0..<RoadTraffic.looks { add("car \(look)", RoadTraffic.mesh(look: look, wheels: !settings.turningWheels)) }
            add("car wheel", RoadTraffic.wheel())
        }
        if settings.turningWheels { for (n, wheel) in wheels.enumerated() { add("wheel \(n)", RoadVehicles.mesh(of: wheel)) } }
        if settings.trains {
            add("cab car", RailTraffic.mesh(isFirst: true))
            add("carriage", RailTraffic.mesh(isFirst: false))
        }
        if settings.paragliders { for look in 0..<Paragliders.looks { add("paraglider \(look)", Paragliders.mesh(look: look)) } }
        if settings.boats {
            add("sloop", LakeBoats.mesh(.sailing))
            add("rowing boat", LakeBoats.mesh(.rowing))
            for side in [1, -1] { add("oar \(side)", LakeBoats.oarMesh(side: Float(side))) }
        }
        return orders
    }

    // MARK: People and flags at the finish

    private func clearFinishCrowd() {
        for entity in crowd.groups + [crowd.flags].compactMap({ $0 }) { entity.removeFromParent() }
        crowd = Crowd()
    }

    private func updateFinishCrowd(dt: Double) {
        guard model.settings.spectators || model.settings.finishFlags, let route, let sampler, let environment else { return }
        let ahead = route.totalMeters - distance
        guard ahead < FinishCrowd.sight + 400 else { if crowd.isPlaced { clearFinishCrowd() }; return }
        crowd.clock += dt
        if !crowd.isPlaced, !crowd.isBuilding, crowd.clock > crowd.next { placeFinishCrowd(route: route, sampler: sampler, environment: environment) }
        let clear = tunnelDark < 0.5 ? FinishCrowd.clear(ahead: ahead) : 0, cheers = ahead < FinishCrowd.cheer
        for (n, entity) in crowd.groups.enumerated() {
            entity.isEnabled = clear > 0.005
            guard clear > 0.005 else { continue }
            let pose = FinishCrowd.pose(group: n, time: crowd.clock, cheers: cheers), mesh = crowd.people[n][pose.index]
            if entity.model?.mesh !== mesh { entity.model?.mesh = mesh }
            entity.position = crowd.origin + SIMD3(0, pose.bounce, 0)
            setClear(entity, clear)
        }
        if let flags = crowd.flags {
            flags.isEnabled = clear > 0.005
            let mesh = crowd.shapes[FinishCrowd.shape(time: crowd.clock)]
            if flags.model?.mesh !== mesh { flags.model?.mesh = mesh }
            setClear(flags, clear)
        }
    }

    /// Looks for the places when the map and the fine ground at the finish are there, and makes the meshes on another thread.
    private func placeFinishCrowd(route: LocalRoute, sampler: TerrainSampler, environment: LiveEnvironment) {
        crowd.next = crowd.clock + 1
        let end = route.totalMeters, place = route.point(at: end), index = OSMDetails.index(atDistance: end, route: route)
        guard case .loaded? = osmStatus[OSMWindows.index(atDistance: end, route: route)], let data = osmDetailData[index], let landCover, let ground = sampler.nearHeight(east: place.x, north: place.y) else { return }
        let level = roadLevels.resolve(at: end, ground: ground)
        // (Nobody stands beside a bridge or in a tunnel.)
        guard level.mode == .ground else { crowd.isPlaced = true; return }
        let surfaces = surfaces, streets = data.streets.filter { street in !street.points.allSatisfy { route.distanceToRoute(east: $0.x, north: $0.y, limit: 60) < 5 } }
        let found = FinishCrowd.scene(route: route, halfWidth: surfaces.width(at: end) / 2, roadHeight: level.height, isFree: { east, north in
            let p = SIMD2(east, north)
            return landCover.landClass(east: east, north: north) != .water && !data.buildings.contains { WaterBirds.isNear($0.ring, p, 0.8) }
                && !streets.contains { street in zip(street.points, street.points.dropFirst()).contains { a, b in
                    let way = b - a, t = min(max(simd_dot(p - a, way) / max(simd_length_squared(way), 1e-6), 0), 1)
                    return simd_distance(a + way * t, p) < street.kind.width / 2 + 0.5
                } }
        }, heightAt: { east, north in sampler.nearHeight(east: east, north: north).map { $0 - surfaces.trench(route: route, east: east, north: north) } })
        guard var scene = found else { return }
        if !model.settings.spectators || !FinishCrowd.come(sunElevation: environment.sunElevation, precipitation: precipitationKind) { scene.people = [] }
        if !model.settings.finishFlags { scene.flags = [] }
        guard !scene.isEmpty else { crowd.isPlaced = true; return }
        crowd.isBuilding = true
        let started = generation, isCold = environment.season == .winter, made = scene
        Task {
            let data = await Task.detached(priority: .utility) { () -> (people: [[MeshData]], flags: [MeshData]) in
                (made.people.isEmpty ? [] : (0..<FinishCrowd.groups).map { group in (0..<FinishCrowd.poses).map { FinishCrowd.people(made, group: group, pose: $0, isCold: isCold) } }.filter { !$0[0].isEmpty },
                 made.flags.isEmpty ? [] : (0..<FinishCrowd.shapes).map { FinishCrowd.flags(made, shape: $0) })
            }.value
            var people: [[MeshResource]] = [], shapes: [MeshResource] = []
            for group in data.people {
                var poses: [MeshResource] = []
                for mesh in group { if let one = try? await MeshResource(from: [figureDescriptor(mesh, name: "spectators")]) { poses.append(one) } }
                if poses.count == FinishCrowd.poses { people.append(poses) }
            }
            for mesh in data.flags { if let one = try? await MeshResource(from: [figureDescriptor(mesh, name: "flags")]) { shapes.append(one) } }
            guard started == generation, crowd.isBuilding else { return }
            crowd.isBuilding = false
            crowd.isPlaced = true
            crowd.origin = made.origin
            crowd.count = made.people.count
            crowd.people = people
            crowd.groups = people.compactMap { vehicle($0[0]) }
            if crowd.groups.count != people.count { return clearFinishCrowd() }
            if shapes.count == FinishCrowd.shapes, let flags = vehicle(shapes[0]) {
                crowd.shapes = shapes
                crowd.flags = flags
                flags.position = made.origin
            }
            for entity in crowd.groups + [crowd.flags].compactMap({ $0 }) { entity.isEnabled = false }
        }
    }

    // MARK: Swans and ducks

    private func clearWaterBirds() {
        for one in waterBirds.values.joined() { one.entity.removeFromParent() }
        waterBirds = [:]
        waterBirdCheck = 0
        for cell in Array(herons.keys) { removeHeron(cell) }
        heronCheck = 0
    }

    private func removeHeron(_ cell: SIMD2<Int>) {
        guard let one = herons.removeValue(forKey: cell) else { return }
        one.body.removeFromParent()
    }

    private func updateHerons(dt: Double) {
        heronCheck -= dt
        if heronCheck <= 0, let environment {
            heronCheck = 1
            let stands = model.settings.herons && Herons.stand(sunElevation: environment.sunElevation, season: environment.season, precipitation: model.settings.weather.precipitation)
            var wanted: [SIMD2<Int>: Herons.Heron] = [:]
            if stands { for k in lakeHerons.keys.sorted() { for heron in lakeHerons[k] ?? [] where wanted[heron.cell] == nil && simd_distance(heron.foot, rider.position) < Herons.range { wanted[heron.cell] = heron } } }
            for (cell, one) in Array(herons) {
                let away = simd_distance(one.heron.foot, rider.position)
                if stands, let heron = Herons.after(one.heron, next: wanted[cell], hasLeft: one.start != nil || one.isGone, away: away) { herons[cell]?.heron = heron } else { removeHeron(cell) }
            }
            if !wanted.isEmpty, heronMeshes.isEmpty { buildAnimalMeshes("heron", into: \.heronMeshes) { [Herons.standing(), Herons.flying(), Herons.wing(side: 1), Herons.wing(side: -1)] } }
            // (Not a `vehicle`: the wings are seen from both sides.)
            guard heronMeshes.count == 4, var material: any Material = figureMaterial else { return }
            material = Self.seenFromBothSides(material)
            for (cell, heron) in wanted where herons[cell] == nil {
                let body = ModelEntity(mesh: heronMeshes[0], materials: [material])
                body.isEnabled = false
                let wings = [Float(1), -1].map { side in
                    let wing = ModelEntity(mesh: heronMeshes[side > 0 ? 2 : 3], materials: [material])
                    wing.position = Herons.shoulder * SIMD3(side, 1, 1)
                    wing.isEnabled = false
                    body.addChild(wing)
                    return wing
                }
                sceneryRoot.addChild(body)
                herons[cell] = HeronOne(heron: heron, body: body, wings: wings, isGone: simd_distance(heron.foot, rider.position) < Herons.tooNear, born: birdClock)
            }
        }
        for cell in herons.keys {
            guard var one = herons[cell] else { continue }
            let away = simd_distance(one.heron.foot, rider.position)
            if one.start == nil, !one.isGone, away < Herons.shy {
                one.start = birdClock
                one.body.model?.mesh = heronMeshes[1]
                for wing in one.wings { wing.isEnabled = true }
            }
            if let start = one.start, birdClock - start > Herons.flight { (one.start, one.isGone) = (nil, true) }
            herons[cell] = one
            let pose = Herons.pose(one.heron, time: birdClock, flying: one.start.map { birdClock - $0 }, away: away), clear = pose.clear * Float(min((birdClock - one.born) / 2, 1)), shows = !one.isGone && clear > 0.005
            if one.body.isEnabled != shows { one.body.isEnabled = shows }
            guard shows else { continue }
            one.body.position = pose.position
            one.body.orientation = pose.orientation
            if let wings = pose.wings { for (n, wing) in one.wings.enumerated() { wing.orientation = simd_quatf(angle: n == 0 ? wings : -wings, axis: [0, 0, 1]) } }
            setClear(one.body, clear)
        }
    }

    private func updateWaterBirds(dt: Double) {
        waterBirdCheck -= dt
        if waterBirdCheck <= 0, let environment {
            waterBirdCheck = 2
            let swims = model.settings.waterBirds && WaterBirds.swim(sunElevation: environment.sunElevation, season: environment.season)
            // (The same shore comes with more than one window: every group only once.)
            var taken = Set<SIMD2<Int>>(), wanted: [SIMD2<Int>: WaterBirds.Group] = [:]
            if swims { for k in lakeBirds.keys.sorted() { for group in lakeBirds[k] ?? [] where taken.insert(group.cell).inserted && simd_distance(group.birds[0].centre, rider.position) < 420 { wanted[group.cell] = group } } }
            for cell in Array(waterBirds.keys) where waterBirds[cell]?.map(\.bird) != wanted[cell]?.birds { for one in waterBirds.removeValue(forKey: cell) ?? [] { one.entity.removeFromParent() } }
            if !wanted.isEmpty, waterBirdMeshes.isEmpty { buildAnimalMeshes("water bird", into: \.waterBirdMeshes) { WaterBirds.Kind.allCases.map(WaterBirds.mesh) } }
            guard waterBirdMeshes.count == WaterBirds.Kind.allCases.count else { return }
            for (cell, group) in wanted where waterBirds[cell] == nil {
                waterBirds[cell] = group.birds.compactMap { bird in
                    guard let entity = vehicle(waterBirdMeshes[bird.kind.rawValue]) else { return nil }
                    entity.isEnabled = false
                    return (entity, bird)
                }
            }
        }
        for one in waterBirds.values.joined() {
            let clear = WaterBirds.clear(away: simd_distance(one.bird.centre, rider.position))
            if one.entity.isEnabled != (clear > 0.005) { one.entity.isEnabled = clear > 0.005 }
            guard clear > 0.005 else { continue }
            let pose = WaterBirds.pose(one.bird, time: birdClock)
            one.entity.position = pose.position
            one.entity.orientation = pose.orientation
            setClear(one.entity, clear)
        }
    }

    // MARK: Butterflies and fireflies

    private func configureInsects(_ environment: LiveEnvironment) {
        insects.isEnabled = false
        insects.model = nil
        insectPlace = nil
        insectCount = 0
        insectKind = model.settings.insects ? MeadowInsects.kind(season: environment.season, sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation) : nil
        guard let insectKind, insectGraphs[insectKind == .butterflies] == nil, !insectsLoading, insectProblem == nil else { return }
        insectsLoading = true
        Task {
            do { insectGraphs[insectKind == .butterflies] = try await ShaderGraphMaterial(named: MeadowInsectGraph.materialPath, from: Data(MeadowInsectGraph.usda(insectKind).utf8)) } catch { insectProblem = String(describing: error) }
            insectsLoading = false
            // (The hour may have changed in the meantime.)
            if let environment = self.environment, insectProblem == nil { configureInsects(environment) }
        }
    }

    /// Makes the mesh again after some way or when more of the ground is known.
    private func updateInsects() {
        insects.isEnabled = insects.model != nil && tunnelDark < 0.5
        guard let insectKind, var material = insectGraphs[insectKind == .butterflies], let route, let sampler, let environment, !insectsBuilding else { return }
        let here = distance
        if let insectPlace, abs(insectPlace - here) < MeadowInsects.renew, insectTiles == tilesArrived { return }
        insectPlace = here
        insectTiles = tilesArrived
        insectsBuilding = true
        let way = surfaces, land = landCover, started = generation, serial = courseSerial
        let light = insectKind == .butterflies ? SunLight.linear(SunLight.unlitFactor(elevation: environment.sunElevation)) : 1
        Task {
            let (mesh, count) = await Task.detached(priority: .utility) {
                let spots = MeadowInsects.spots(insectKind, route: route, at: here, halfWidth: { way.width(at: $0) / 2 }, isFree: { east, north in
                    let kind = land?.landClass(east: east, north: north) ?? .unknown
                    return kind == .meadow || kind == .farmland || kind == .scrub || kind == .unknown || (kind == .forest && insectKind == .fireflies)
                }, heightAt: { sampler.height(east: $0, north: $1) })
                return (MeadowInsects.mesh(insectKind, spots), spots.count)
            }.value
            insectsBuilding = false
            guard started == generation, serial == courseSerial else { return }
            insectCount = count
            guard !mesh.isEmpty, let resource = try? await MeshResource(from: [descriptor(mesh, name: "insects")]), started == generation, serial == courseSerial else {
                if mesh.isEmpty { insects.model = nil }
                return
            }
            do { try material.setParameter(name: MeadowInsectGraph.Input.light.rawValue, value: .float(light)) } catch { insectProblem = String(describing: error) }
            material.writesDepth = false
            material.faceCulling = .none
            var made = ModelComponent(mesh: resource, materials: [material])
            made.boundsMargin = 2
            insects.model = made
            insects.components.set(DynamicLightShadowComponent(castsShadow: false))
        }
    }

    // MARK: Bats, seeds and moths

    private func clearBats() {
        for one in bats.values.joined() { one.entity.removeFromParent() }
        bats = [:]
        batCheck = 0
    }

    private func updateBats(dt: Double) {
        batCheck -= dt
        if batCheck <= 0, let route, let sampler, let environment {
            batCheck = 1
            let fly = model.settings.bats && Bats.fly(season: environment.season, sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation)
            let wanted = fly ? Bats.pieces(at: distance, total: route.totalMeters) : []
            for k in Array(bats.keys) where !wanted.contains(k) { for one in bats.removeValue(forKey: k) ?? [] { one.entity.removeFromParent() } }
            if fly, batMeshes.isEmpty { buildAnimalMeshes("bat", into: \.batMeshes) { [Bats.mesh()] } }
            // (The houses have to be known first.)
            for k in wanted where bats[k] == nil && !batMeshes.isEmpty {
                let details = OSMDetails.indices(route: route, from: max(Double(k) * Bats.spacing - 30, 0), to: Double(k + 1) * Bats.spacing + 30).map { osmDetailData[$0] }
                guard landCover != nil, !details.contains(where: { $0 == nil }) else { continue }
                let houses = details.compactMap { $0 }.flatMap(\.buildings)
                guard let made = Bats.bats(piece: k, route: route, isFree: { east, north, within in
                    let p = SIMD2(east, north)
                    return [SIMD2(0, 0), SIMD2(within, 0), SIMD2(-within, 0), SIMD2(0, within), SIMD2(0, -within)].allSatisfy { landCover?.landClass(east: p.x + $0.x, north: p.y + $0.y) != .forest }
                        && !houses.contains { house in PolygonTriangulator.contains(house.ring, p) || house.ring.contains { simd_distance($0, p) < within + 3 } }
                }, heightAt: { sampler.nearHeight(east: $0, north: $1) }) else { continue }
                // (Seen from below and with wings that go up and down: from both sides. Not a `vehicle`, whose material would be put back.)
                guard var material: any Material = figureMaterial else { continue }
                material = Self.seenFromBothSides(material)
                bats[k] = made.map { bat in
                    let entity = ModelEntity(mesh: batMeshes[0], materials: [material])
                    entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                    sceneryRoot.addChild(entity)
                    entity.isEnabled = false
                    return (entity, bat)
                }
            }
        }
        for one in bats.values.joined() {
            let clear = tunnelDark < 0.5 ? Bats.clear(away: simd_distance(one.bat.centre, rider.position)) : 0
            if one.entity.isEnabled != (clear > 0.005) { one.entity.isEnabled = clear > 0.005 }
            guard clear > 0.005 else { continue }
            let pose = Bats.pose(one.bat, time: birdClock)
            one.entity.transform = Transform(scale: SIMD3(1, pose.wings, 1), rotation: pose.orientation, translation: pose.position)
            setClear(one.entity, clear)
        }
    }

    private func configureFloaters(_ environment: LiveEnvironment) {
        seeds.isEnabled = false
        seeds.model = nil
        seedPlace = nil
        seedCount = 0
        let weather = model.settings.weather.precipitation
        seedsFly = model.settings.seeds && Floaters.seedsFly(season: environment.season, sunElevation: environment.sunElevation, sky: environment.sky, precipitation: weather)
        mothsFly = model.settings.moths && model.settings.nightLights && Floaters.mothsFly(season: environment.season, sunElevation: environment.sunElevation, sky: environment.sky, precipitation: weather)
        if seedsFly { loadFloaters(.seeds) }
        if mothsFly { loadFloaters(.moths) }
    }

    private func loadFloaters(_ kind: Floaters.Kind) {
        guard floaterGraphs[kind] == nil, floaterProblem == nil, floatersLoading.insert(kind).inserted else { return }
        Task {
            do {
                var material = try await ShaderGraphMaterial(named: FloaterGraph.materialPath, from: Data(FloaterGraph.usda(kind).utf8))
                material.writesDepth = false
                material.faceCulling = .none
                floaterGraphs[kind] = material
                // (The lamps that are there already.)
                if kind == .moths {
                    for lamps in detailLamps.values {
                        guard let moths = lamps.findEntity(named: "moths") as? ModelEntity else { continue }
                        moths.model?.materials = [material]
                        moths.isEnabled = true
                    }
                }
            } catch { floaterProblem = String(describing: error) }
            floatersLoading.remove(kind)
        }
    }

    private func updateSeeds() {
        seeds.isEnabled = seeds.model != nil && tunnelDark < 0.5
        guard seedsFly, var material = floaterGraphs[.seeds], let route, let sampler, let environment, !seedsBuilding else { return }
        let here = distance
        if let seedPlace, abs(seedPlace - here) < Floaters.renew, seedTiles == tilesArrived { return }
        seedPlace = here
        seedTiles = tilesArrived
        seedsBuilding = true
        let land = landCover, started = generation, serial = courseSerial, light = SunLight.linear(SunLight.unlitFactor(elevation: environment.sunElevation))
        Task {
            let (mesh, count) = await Task.detached(priority: .utility) {
                let spots = Floaters.seeds(route: route, at: here, isMeadow: { land?.landClass(east: $0, north: $1) == .meadow }, heightAt: { sampler.height(east: $0, north: $1) })
                return (Floaters.mesh(spots), spots.count)
            }.value
            seedsBuilding = false
            guard started == generation, serial == courseSerial, seedsFly else { return }
            seedCount = count
            guard !mesh.isEmpty, let resource = try? await MeshResource(from: [descriptor(mesh, name: "seeds")]), started == generation, serial == courseSerial, seedsFly else {
                if mesh.isEmpty { seeds.model = nil }
                return
            }
            do { try material.setParameter(name: FloaterGraph.Input.light.rawValue, value: .float(light)) } catch { floaterProblem = String(describing: error) }
            var made = ModelComponent(mesh: resource, materials: [material])
            made.boundsMargin = 7
            seeds.model = made
            seeds.components.set(DynamicLightShadowComponent(castsShadow: false))
        }
    }

    // MARK: Glints on snow, snow that slides off trees

    private func configureGlints(_ environment: LiveEnvironment) {
        glints.isEnabled = false
        glints.model = nil
        (glintPlace, glintCount, glintOpen, glintWanted, glintStep, glintCheck) = (nil, 0, 0, 0, -1, 0)
        glintsShine = model.settings.snowGlints && SnowGlints.shine(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation)
        guard glintsShine, glintGraph == nil, glintProblem == nil, !glintLoading else { return }
        glintLoading = true
        Task {
            do {
                var material = try await ShaderGraphMaterial(named: SnowGlintGraph.materialPath, from: Data(SnowGlintGraph.usda().utf8))
                material.writesDepth = false
                material.faceCulling = .none
                glintGraph = material
            } catch { glintProblem = String(describing: error) }
            glintLoading = false
        }
    }

    private func updateGlints(dt: Double) {
        guard glintsShine, var material = glintGraph, let route, let sampler, let environment else { return }
        let sun = environment.sunDirection, eye = camera.position(relativeTo: root)
        // Not in the shade of a mountain, and not in a tunnel. (Between trees there is always some sun.)
        glintCheck -= dt
        if glintCheck <= 0 {
            glintCheck = 0.4
            glintWanted = tunnelDark > 0.1 ? 0 : SunGlare.open(eye: SIMD3<Double>(eye), direction: SIMD3<Double>(sun), heightAt: { sampler.height(east: $0, north: $1) }, isWood: { _, _ in false })
        }
        glintOpen += (glintWanted - glintOpen) * Float(min(dt * 3, 1))
        let step = Int((glintOpen * 12).rounded())
        glints.isEnabled = glints.model != nil && step > 0
        if step != glintStep, step > 0 {
            glintStep = step
            let flat = simd_normalize(SIMD2(sun.x, sun.z) + SIMD2(1e-6, 0))
            do {
                try material.setParameter(name: SnowGlintGraph.Input.light.rawValue, value: .float(Float(step) / 12 * 2.5))
                try material.setParameter(name: SnowGlintGraph.Input.sunEast.rawValue, value: .float(flat.x))
                try material.setParameter(name: SnowGlintGraph.Input.sunSouth.rawValue, value: .float(flat.y))
                glintGraph = material
                if glints.model != nil { glints.model?.materials = [material] }
            } catch { glintProblem = String(describing: error) }
        }
        let here = distance
        if glintsBuilding { return }
        if let glintPlace, abs(glintPlace - here) < SnowGlints.renew, glintTiles == tilesArrived { return }
        guard let landCover else { return }
        glintPlace = here
        glintTiles = tilesArrived
        glintsBuilding = true
        let started = generation, serial = courseSerial, way = surfaces, snowLine = environment.snowLine
        Task {
            let (mesh, count) = await Task.detached(priority: .utility) {
                let spots = SnowGlints.spots(route: route, at: here, snowLine: snowLine, halfWidth: { way.width(at: $0) / 2 }, isOpen: { [.meadow, .farmland, .scrub, .unknown, .glacier].contains(landCover.landClass(east: $0, north: $1)) },
                                             heightAt: { east, north in sampler.nearHeight(east: east, north: north).map { $0 - way.trench(route: route, east: east, north: north) } })
                return (SnowGlints.mesh(spots), spots.count)
            }.value
            glintsBuilding = false
            guard started == generation, serial == courseSerial, glintsShine else { return }
            glintCount = count
            guard !mesh.isEmpty, let resource = try? await MeshResource(from: [descriptor(mesh, name: "glints")]), started == generation, serial == courseSerial, glintsShine, let current = glintGraph else {
                if mesh.isEmpty { glints.model = nil }
                return
            }
            glints.model = ModelComponent(mesh: resource, materials: [current])
            glints.components.set(DynamicLightShadowComponent(castsShadow: false))
        }
    }

    private func updateSnowSlides(dt: Double) {
        slideSnow.advance(dt)
        guard model.settings.snowSlides, tunnelDark < 0.1, SnowSlides.canFall(precipitation: precipitationKind), !snowTrees.isEmpty else { return }
        for k in snowTrees.keys where chunks[k] == nil { snowTrees[k] = nil }
        for place in slides.step(dt, rider: rider.position, forward: rider.orientation.act(SIMD3(0, 0, -1)), trees: { snowTrees.values.flatMap { $0 } }) { slideSnow.fall(at: place) }
    }

    // MARK: Rings on the lakes

    private func configureRings(_ environment: LiveEnvironment) {
        rings.isEnabled = false
        rings.model = nil
        ringPlace = nil
        ringCount = 0
        ringKind = model.settings.waterRings ? WaterRings.kind(season: environment.season, precipitation: model.settings.weather.precipitation) : nil
        guard let ringKind, ringGraphs[ringKind] == nil, !ringsLoading, ringProblem == nil else { return }
        ringsLoading = true
        Task {
            do { ringGraphs[ringKind] = try await ShaderGraphMaterial(named: WaterRingGraph.materialPath, from: Data(WaterRingGraph.usda(ringKind).utf8)) } catch { ringProblem = String(describing: error) }
            ringsLoading = false
            // (The weather may have changed in the meantime.)
            if let environment = self.environment, ringProblem == nil { configureRings(environment) }
        }
    }

    /// Makes the mesh again after some way or when a lake was built.
    private func updateRings() {
        rings.isEnabled = rings.model != nil && tunnelDark < 0.5
        guard let ringKind, var material = ringGraphs[ringKind], let environment, !ringsBuilding else { return }
        let here = rider.position
        if let ringPlace, Double(simd_distance(ringPlace, here)) < WaterRings.renew(ringKind) { return }
        ringPlace = here
        let lakes = ringLakes.keys.sorted().flatMap { ringLakes[$0] ?? [] }
        guard !lakes.isEmpty else {
            rings.model = nil
            ringCount = 0
            return
        }
        ringsBuilding = true
        let started = generation, serial = courseSerial, light = SunLight.linear(SunLight.unlitFactor(elevation: environment.sunElevation))
        Task {
            let (mesh, count) = await Task.detached(priority: .utility) {
                let spots = WaterRings.spots(ringKind, lakes: lakes, around: SIMD2(Double(here.x), Double(-here.z)))
                return (WaterRings.mesh(spots), spots.count)
            }.value
            ringsBuilding = false
            guard started == generation, serial == courseSerial, ringKind == self.ringKind else { return }
            ringCount = count
            guard !mesh.isEmpty, let resource = try? await MeshResource(from: [descriptor(mesh, name: "rings")]), started == generation, serial == courseSerial, ringKind == self.ringKind else {
                if mesh.isEmpty { rings.model = nil }
                return
            }
            do { try material.setParameter(name: WaterRingGraph.Input.light.rawValue, value: .float(light)) } catch { ringProblem = String(describing: error) }
            material.writesDepth = false
            material.faceCulling = .none
            var made = ModelComponent(mesh: resource, materials: [material])
            made.boundsMargin = 6
            rings.model = made
            rings.components.set(DynamicLightShadowComponent(castsShadow: false))
        }
    }

    // MARK: Birds and mist

    private func clearBirds() {
        for flight in flights.values { for one in flight { one.entity.removeFromParent() } }
        flights = [:]
        birdCheck = 0
    }

    private func updateBirds(dt: Double) {
        birdClock += dt
        birdCheck -= dt
        if birdCheck <= 0, let route, let sampler, let environment, let objectMaterial {
            birdCheck = 1
            let fly = model.settings.birds && BirdFlight.flies(sunElevation: environment.sunElevation, sky: environment.sky, precipitation: model.settings.weather.precipitation)
            let wanted = fly ? BirdFlight.pieces(at: distance, total: route.totalMeters) : []
            for k in Array(flights.keys) where !wanted.contains(k) { for one in flights.removeValue(forKey: k) ?? [] { one.entity.removeFromParent() } }
            if birdMesh == nil { birdMesh = try? MeshResource.generate(from: [descriptor(BirdFlight.mesh(), name: "bird")]) }
            for k in wanted where flights[k] == nil {
                guard let birdMesh, let birds = BirdFlight.birds(piece: k, route: route, heightAt: { sampler.height(east: $0, north: $1) }) else { continue }
                var material = objectMaterial
                material = Self.seenFromBothSides(material)
                flights[k] = birds.map { bird in
                    let entity = ModelEntity(mesh: birdMesh, materials: [material])
                    entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                    sceneryRoot.addChild(entity)
                    return (entity, bird)
                }
            }
        }
        for flight in flights.values {
            for (entity, bird) in flight {
                let pose = BirdFlight.pose(bird, time: birdClock)
                entity.transform = Transform(scale: SIMD3(1, pose.wings, 1) * bird.size, rotation: pose.orientation, translation: pose.position)
                entity.isEnabled = tunnelDark < 0.5
            }
        }
    }

    private func configureMist() {
        mistMaterial = nil
        mistPlace = nil
        mist.isEnabled = false
        guard model.settings.valleyMist, let environment else { return }
        let amount = ValleyMist.strength(sunElevation: environment.sunElevation, sunAzimuth: environment.sunAzimuth, sky: environment.sky, precipitation: model.settings.weather.precipitation)
        guard amount > 0.02 else { return }
        guard let mistGraph else {
            guard !mistLoading, mistProblem == nil else { return }
            mistLoading = true
            Task {
                do { self.mistGraph = try await ShaderGraphMaterial(named: MistGraph.materialPath, from: Data(MistGraph.usda().utf8)) } catch { mistProblem = String(describing: error) }
                mistLoading = false
                if self.mistGraph != nil { configureMist() }
            }
            return
        }
        do {
            var material = mistGraph
            let colour = ValleyMist.colour(horizon: SkyBaker.horizonColor(sunElevation: environment.sunElevation, sky: environment.sky), light: max(SunLight.unlitFactor(elevation: environment.sunElevation), 0.35))
            try material.setParameter(name: MistGraph.Input.colour.rawValue, value: .color(CGColor(srgbRed: CGFloat(colour.x), green: CGFloat(colour.y), blue: CGFloat(colour.z), alpha: 1)))
            try material.setParameter(name: MistGraph.Input.strength.rawValue, value: .float(amount))
            material.writesDepth = false
            material.faceCulling = .none
            mistMaterial = material
        } catch { mistProblem = String(describing: error) }
    }

    /// Makes the sheets for the place of the rider, again after some way or when more of the terrain is known.
    private func updateMist() {
        guard let mistMaterial, let route, let sampler, !mistBuilding else { return }
        let here = route.point(at: distance)
        if let mistPlace, simd_distance(mistPlace, here) < ValleyMist.renew, tilesArrived < mistTiles + 12 { return }
        mistPlace = here
        mistTiles = tilesArrived
        mistBuilding = true
        let started = generation, serial = courseSerial
        Task {
            let mesh = await Task.detached(priority: .utility) { ValleyMist.mesh(around: here) { sampler.height(east: $0, north: $1, zoom: 12) ?? sampler.height(east: $0, north: $1, zoom: 10) } }.value
            mistBuilding = false
            guard started == generation, serial == courseSerial, !mesh.isEmpty, let resource = try? await MeshResource(from: [descriptor(mesh, name: "mist")]) else { return }
            mist.model = ModelComponent(mesh: resource, materials: [mistMaterial])
            mist.components.set(DynamicLightShadowComponent(castsShadow: false))
            mist.isEnabled = true
        }
    }

    // MARK: Smoke

    private var smokeAmount: Float {
        guard model.settings.chimneySmoke, let environment else { return 0 }
        return ChimneySmoke.strength(season: environment.season, sunElevation: environment.sunElevation, precipitation: model.settings.weather.precipitation)
    }

    private func configureSmoke() {
        smokeMaterial = nil
        let amount = smokeAmount
        if amount > 0, let environment {
            guard let smokeGraph else { return loadSmokeGraph() }
            do {
                var material = smokeGraph
                let sky = environment.sky, light = CGFloat(0.9 * SunLight.linear(SunLight.unlitFactor(elevation: environment.sunElevation)))
                func set(_ input: SmokeGraph.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
                try set(.colour, .color(CGColor(colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!, components: [light, light, light * 1.03, 1])!))
                try set(.strength, .float(amount))
                try set(.fogLength, .float(sky.hasObjectHaze ? Float(sky.hazeLength) : 5000))
                material.writesDepth = false
                material.faceCulling = .none
                smokeMaterial = material
            } catch { smokeProblem = String(describing: error) }
        }
        for entity in detailSmoke.values { show(smokeOf: entity) }
    }

    private func show(smokeOf entity: ModelEntity) {
        entity.isEnabled = smokeMaterial != nil
        if let smokeMaterial { entity.model?.materials = [smokeMaterial] }
    }

    private func loadSmokeGraph() {
        guard !smokeLoading, smokeProblem == nil else { return }
        smokeLoading = true
        Task {
            do { smokeGraph = try await ShaderGraphMaterial(named: SmokeGraph.materialPath, from: Data(SmokeGraph.usda().utf8)) } catch { smokeProblem = String(describing: error) }
            smokeLoading = false
            if smokeGraph != nil { configureSmoke() }
        }
    }

    private func loadLeafGraph(petals: Bool) {
        guard !leafLoading, leafProblem == nil else { return }
        leafLoading = true
        Task {
            do { leafGraphs[petals] = try await ShaderGraphMaterial(named: LeafGraph.materialPath, from: Data(LeafGraph.usda(petals: petals).utf8)) } catch { leafProblem = String(describing: error) }
            leafLoading = false
            if leafProblem == nil { configureLeaves() }
        }
    }

    /// Moves the leaves down; twice a second it is looked up again where trees are close by.
    private func updateLeaves(dt: Double) {
        guard !leafTiles.isEmpty else { return }
        leafClock += dt
        leafCheck -= dt
        let place = camera.position(relativeTo: root), origins = PrecipitationMesh.tileOrigins(camera: place, time: leafClock, fallSpeed: FallingLeaves.fallSpeed)
        // (A tile that has gone round to another place has to be looked up at once.)
        if leafCheck <= 0 || zip(leafTiles, origins).contains(where: { simd_distance($0.position, $1) > 1 }) {
            leafCheck = 0.5
            for k in leafTrees.keys where chunks[k] == nil { leafTrees[k] = nil }
            let near = leafTrees.values.joined().filter { abs($0.foot.x - place.x) < 40 && abs($0.foot.z - place.z) < 40 }
            for (k, kind) in FallingLeaves.shown(origins: origins, trees: near).enumerated() where k < leafTiles.count {
                leafTiles[k].isEnabled = kind != nil && tunnelDark < 0.5
                if let kind, kind != leafKinds[k], let mesh = leafMeshes[kind] {
                    leafTiles[k].model?.mesh = mesh
                    leafKinds[k] = kind
                }
            }
        }
        for (tile, origin) in zip(leafTiles, origins) { tile.position = origin }
    }

    /// The disc lies between the sky and the clouds, so clouds and mountains cover it.
    private func updateSunDisc(_ environment: LiveEnvironment) {
        let sky = environment.sky
        sunDisc.isEnabled = environment.sunElevation > -1 && sky.sunVisibility > 0.3 && !sky.hasObjectHaze
        guard sunDisc.isEnabled else { return }
        let distance: Float = 119_500, colour = SunLight.color(elevation: environment.sunElevation)
        var material = PhysicallyBasedMaterial()
        material.baseColor = .init(tint: .black)
        material.emissiveColor = .init(color: UIColor(red: CGFloat(colour.x), green: CGFloat(colour.y), blue: CGFloat(colour.z), alpha: 1))
        material.emissiveIntensity = Self.sunDiscBrightness
        sunDisc.model = ModelComponent(mesh: .generateSphere(radius: distance * 0.0105), materials: [material])
        sunDisc.position = environment.sunDirection * distance
        sunDisc.components.set(DynamicLightShadowComponent(castsShadow: false))
    }

    private func updateSun(_ environment: LiveEnvironment) {
        updateSunDisc(environment)
        let direction = environment.sunDirection
        guard shadowShare == 0 else {
            sun.light.color = .white
            sun.light.intensity = Self.shadowSunLux * shadowShare
            // Four shadow maps, the nearest ones small: the shadow of the rider shows the bike, and wires throw lines instead of dots. A larger
            // depth bias makes the shadow of the rider vanish, a smaller one leaves stripes on roofs under a low sun.
            var shadow = DirectionalLightComponent.Shadow(shadowProjection: .automatic(maximumDistance: Self.shadowReach), depthBias: 3)
            shadow.cascades = .fixed(4, bias: -0.5)
            if softShadows {
                shadow.shadowProjection = .automatic(maximumDistance: ShadowRules.nearReach)
                shadow.cascades = .fixed(2, bias: -0.5)          // (with one, the wheels are gone from the shadow of the rider)
            }
            sun.shadow = shadow
            sun.look(at: .zero, from: direction * 100, relativeTo: nil)
            return
        }
        sun.shadow = nil
        let colour = SunLight.color(elevation: environment.sunElevation)
        sun.light.color = UIColor(red: CGFloat(colour.x), green: CGFloat(colour.y), blue: CGFloat(colour.z), alpha: 1)
        sunBaseIntensity = Float(3500 * SunLight.strength(elevation: environment.sunElevation) * environment.sky.sunVisibility + 150)
        sun.light.intensity = currentSunIntensity(flash: lastFlash)
        let target = rider.position
        sun.look(at: target, from: target + direction * 100, relativeTo: nil)
    }

    /// Makes the picture of the surroundings (`SkyLightMap`) when the scene is new or the land around has another colour (snow above the snow line).
    private func updateSkyLight(dt: Double) {
        guard surfacesLit, let environment else { return }
        if skyLightMade?.generation != generation { skyLightNext = nil }
        if var next = skyLightNext {
            next.clock += dt
            if let skyLightMap, next.clock < 4 {
                skyLight.components.set(ImageBasedLightComponent(source: .blend(skyLightMap, next.map, Float(next.clock / 4))))
                skyLightNext = next
            } else {
                skyLight.components.set(ImageBasedLightComponent(source: .single(next.map)))
                (skyLightMap, skyLightNext) = (next.map, nil)
            }
            return
        }
        guard !skyLightBuilding else { return }
        let ground = SkyLightMap.ground(altitude: lastGround, environment: environment), isNew = skyLightMade?.generation != generation
        if !isNew, let made = skyLightMade, simd_distance(made.ground, ground) < 0.12 { return }
        skyLightBuilding = true
        let started = generation, share = shadowShare
        Task {
            do {
                let began = ContinuousClock.now
                let image = try await Task.detached(priority: .userInitiated) { try Self.halfFloatImage(SkyLightMap(environment: environment, ground: ground, share: share)) }.value
                // (Nothing shows this picture itself: no sky is kept of it.)
                let map = try await EnvironmentResource(equirectangular: image, options: .init(skyboxMode: .discard))
                skyLightMilliseconds = (ContinuousClock.now - began) / .milliseconds(1)
                if started == generation {
                    skyLightMade = (started, ground)
                    if isNew || skyLightMap == nil {
                        skyLight.components.set(ImageBasedLightComponent(source: .single(map)))
                        skyLightMap = map
                    } else { skyLightNext = (map, 0) }
                }
            } catch {
                // (Without it all shade would be black: back to the surfaces with their own glow.)
                skyLightProblem = String(describing: error)
                rebuildAll()
            }
            skyLightBuilding = false
        }
    }

    /// Linear light in half floats, as `EnvironmentResource` takes it.
    nonisolated private static func halfFloatImage(_ map: SkyLightMap) throws -> CGImage {
        let info = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        guard let provider = CGDataProvider(data: map.pixels.withUnsafeBytes { Data($0) } as CFData), let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
              let image = CGImage(width: map.width, height: map.height, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: map.width * 8, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw TextureFailure() }
        return image
    }

    // MARK: Per frame

    func step(deltaTime dt: Double) {
        if framesDrawn < 20 {
            framesDrawn += 1
            if isDrawing { model.viewsReady += 1 }
        }
        guard let route, environment != nil else {
            return
        }
        if model.settings != appliedSettings {
            if model.settings.render.contains(.softshadows), !hasSunlitGraph() { return }          // (a moment, once)
            rebuildAll()
            return
        }
        let started = ContinuousClock.now
        defer {
            let time = (ContinuousClock.now - started) / .milliseconds(1)
            stepTime = (stepTime.sum + time, stepTime.frames + 1, max(stepTime.longest, time))
        }
        if model.sport != appliedSport { updateRiderModel() }
        if let scrub = model.scrubTo {
            distance = min(max(scrub, 0), route.totalMeters)
            model.scrubTo = nil
            smoothedTarget = nil
            lastHeading = nil
            cameraMovement.reset()
            osmWaitStart = nil
            puffs.reset()
            breath.reset()
            clearTraffic()
            clearTrailLife()
            clearConfetti()
            for group in groups { group.jumped() }
        }

        let distanceBefore = distance, phaseBefore = crankPhase
        // Ride: wait (and count the waiting) when the road ahead is not built yet.
        waitingNow = false
        if model.isPlaying, distance < route.totalMeters {
            if roadReady(at: min(distance + 60, route.totalMeters)) {
                distance = min(distance + model.speedKmh / 3.6 * dt, route.totalMeters)
                crankPhase += model.sport.cyclesPerSecond(cadence: model.cadence) * dt
                wheelAngle += model.speedKmh / 3.6 * dt / Double(RiderMesh.wheelRadius)
                recorder.add(dt)
                recorder.note(dt, after: workBefore + workDone)
            } else {
                waitingNow = true
                waiting += dt
            }
        }

        probe?.frames.append(dt)
        (workBefore, workDone) = (workDone, [])
        streamingClock += dt
        if streamingClock >= 0.4 {
            streamingClock = 0
            timed("streaming") { updateStreaming() }
        }
        runPendingWork()
        hazeClock += dt
        if hazeClock >= 0.5 {
            hazeClock = 0
            updateChunkDetail()
            updateHaze()
        }
        updateCamera(route: route, dt: dt)
        cameraMovement.step(position: camera.position(relativeTo: nil), orientation: camera.orientation(relativeTo: nil), view: CameraMode.allCases.firstIndex(of: model.cameraMode) ?? 0,
                            isMoving: distance != distanceBefore, dt: dt)
        if softShadows { softMap?.update(rider: rider.position(relativeTo: sceneryRoot), dt: dt) }
        updateGlare(dt: dt)
        updateGroundContact(from: distanceBefore, phase: phaseBefore, dt: dt)
        updatePrecipitation(dt: dt)
        updateLeaves(dt: dt)
        updateStorm(dt: dt)
        updateClouds(dt: dt)
        updateRotors(dt: dt)
        updateStreams(dt: dt)
        updateBirds(dt: dt)
        updateSky(dt: dt)
        updateReeds()
        updateGliders(dt: dt)
        updateBoats(dt: dt)
        updateHerds(dt: dt)
        updateInsects()
        updateRings()
        updateSeeds()
        updateGlints(dt: dt)
        updateOpen(dt: dt)
        updateSnowSlides(dt: dt)
        updateYards(dt: dt)
        updateBats(dt: dt)
        updateMist()
        updateSnow(dt: dt)
        updateSkyLight(dt: dt)
        updateLights()
        updatePicture(dt: dt)
        updateLifts(dt: dt)
        updateCars(dt: dt)
        updateDrift(dt: dt)
        updateWhirl(meters: distance - distanceBefore, dt: dt)
        updateTrains(dt: dt)
        updateHikers(dt: dt)
        updateAlpineAnimals(dt: dt)
        updateWaterBirds(dt: dt)
        updateHerons(dt: dt)
        updateConfetti(from: distanceBefore, dt: dt)
        updateFinishCrowd(dt: dt)
        for group in groups { group.step(dt) }
        updateMirror(dt: dt)

        metricsClock += dt
        if metricsClock >= 0.5 {
            metricsClock = 0
            stepText = String(format: "%.2f ms a frame, longest %.1f", stepTime.sum / Double(max(stepTime.frames, 1)), stepTime.longest)
            stepTime = (0, 0, 0)
            timed("report") { publishMetrics() }
        }
    }

    /// Notes how long something took on the main thread, for the late frames of the report (`FrameRecorder.note`).
    private func timed(_ kind: String, _ work: () -> Void) {
        let began = CACurrentMediaTime()
        work()
        workDone.append((kind, (CACurrentMediaTime() - began) * 1000))
    }

    /// Sound and dust of the wheels or shoes on the ground they touch, after the ride moved on from a distance and a phase of the figure.
    private func updateGroundContact(from distanceBefore: Double, phase phaseBefore: Double, dt: Double) {
        guard let environment, isShown else { return }
        let rolled = distance - distanceBefore
        let moving = model.isPlaying && !waitingNow && rolled > 0
        let surface = surfaces.surface(at: distance), sport = model.sport
        let inTunnel = tunnelDark > 0.5
        let snowy = SceneryRules.isSnowy(surface, altitude: lastGround, snowLine: environment.snowLine, inTunnel: inTunnel)
        // (Frozen in winter.)
        let isWading = environment.season != .winter && waterFords.values.contains { $0.contains { $0.contains(distance) } }
        let ground: GroundContact = isWading ? .wetAsphalt : GroundContact.on(surface, snowy: snowy, wet: precipitationKind == .rain && !inTunnel)
        let speed = model.speedKmh / 3.6
        let mix = RideSoundMix.make(ground: ground, sport: sport, metersPerSecond: speed, moving: moving && model.rideSounds)
        sound.ride(mix)

        let kind: GroundPuffKind? = isWading ? .spray : .on(surface, snowy: snowy, precipitation: precipitationKind, season: environment.season, inTunnel: inTunnel)
        thrownKind = kind
        // (`ParticleGroup` draws clods of mud instead.)
        let puffKind = kind == .mud && model.settings.render.contains(.particles) ? nil : kind
        puffs.advance(dt)
        if moving {
            let forward = rider.orientation.act(SIMD3<Float>(0, 0, -1))
            if sport == .cycling {
                let axle = RiderMesh.rearAxle
                puffs.roll(puffKind, meters: rolled, speed: speed, at: rider.position + rider.orientation.act(SIMD3(0, 0, axle.z)), forward: forward)
            } else if let landing = Footfall.landing(from: phaseBefore, to: crankPhase) {
                if let mix { sound.step(landing.foot, count: landing.count, ground: ground, volume: mix.step) }
                let shoe = SIMD3<Float>(landing.foot == .right ? 0.085 : -0.085, 0, -0.25)
                puffs.step(puffKind, at: rider.position + rider.orientation.act(shoe), forward: forward)
            }
        }
        updateBreath(dt: dt, moving: moving, snowLine: environment.snowLine, season: environment.season)
        sound.update(dt)
        drawPuffs()
        guard metricsClock + dt >= 0.5 else { return }         // (the report is written now)
        rideText = "\(ground.rawValue) (tyres \(mix?.rolling ?? 0), wind \(mix?.wind ?? 0), step \(mix?.step ?? 0)), \(sound.state), "
            + "\(sound.stepsPlayed) steps played, \(kind.map(\.rawValue) ?? "no dust"), \(puffs.puffs.count(where: \.isAlive)) puffs"
    }

    /// The breath in the cold, at the mouth of the figure. (Not seen from the saddle: there it would lie in front of the eyes.)
    private func updateBreath(dt: Double, moving: Bool, snowLine: Double, season: LiveSeason) {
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

    private func clearConfetti() {
        confetti = nil
        for entity in confettiEntities { entity.removeFromParent() }
        confettiEntities = []
    }

    /// Fires the confetti when the rider reaches the finish, and moves the pieces.
    private func updateConfetti(from before: Double, dt: Double) {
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
    private func drawPuffs() {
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
    private func puffMaterial(_ puff: GroundPuffs.Puff) -> UnlitMaterial? {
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

    private func roadReady(at meters: Double) -> Bool {
        guard let route else { return false }
        if meters >= route.totalMeters - 1 { return true }
        guard chunks[Int(meters / Self.chunkLength)] != nil else { return false }
        // The fine terrain under the rider and under the road ahead must be drawn too: without it only the coarse levels (lower and
        // blocky) are there, and the camera ends up inside them with no road or figure in sight.
        return groundReady(at: meters) && groundReady(at: max(0, meters - 60))
    }

    /// The fine (zoom 14) terrain tile at a distance along the route is drawn, or cannot be (its heights did not load).
    private func groundReady(at meters: Double) -> Bool {
        guard let route, let frame else { return true }
        let p = route.point(at: meters)
        let g = frame.geo(east: p.x, north: p.y)
        let id = TileMath.tile(latitude: g.latitude, longitude: g.longitude, zoom: 14)
        if terrainEntities[id] != nil { return true }
        if case .failed? = tileStatus[id] { return true }
        return false
    }

    private func groundHeight(east: Double, north: Double) -> Double {
        if let h = sampler?.height(east: east, north: north) { lastGround = h }
        return lastGround
    }

    /// The height of the road in the middle of the rider's lane. The ribbon is straight from the middle of the road to its edge, which is at most 0.6 m
    /// higher or lower (`SceneryChunk`): the wheels follow it and not the ground under it.
    private func laneHeight(route: LocalRoute, at distanceAlong: Double, oncoming: Bool = false) -> Double {
        // (Straight on beyond the ends of the course.)
        let inside = min(max(distanceAlong, 0), route.totalMeters), t = route.tangent(at: inside), p = route.point(at: inside) + t * (distanceAlong - inside)
        let middle = roadHeight(east: p.x, north: p.y, at: distanceAlong)
        let offset = surfaces.ridingOffset(at: distanceAlong), half = surfaces.width(at: distanceAlong) / 2
        guard offset > 0.01, half > 0.1 else { return middle }
        let side = oncoming ? -half : half, edge = roadHeight(east: p.x + t.y * side, north: p.y - t.x * side, at: distanceAlong)
        lastGround = middle
        return middle + min(max(edge - middle, -0.6), 0.6) * min(offset / half, 1)
    }

    /// The height of the road at a place and its distance along the route: the ground, or the levelled road on a bridge or in a tunnel.
    private func roadHeight(east: Double, north: Double, at distanceAlong: Double) -> Double {
        let ground = groundHeight(east: east, north: north)
        let steps = detailClimbs.isEmpty ? 0 : detailClimbs.values.joined().map { $0.lift(at: distanceAlong) }.max() ?? 0
        return roadLevels.resolve(at: distanceAlong, ground: ground).height + steps
    }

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

    private func updateCamera(route: LocalRoute, dt: Double) {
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

    // MARK: Streaming

    private func ringTiles(around centre: TileID, radius: Int) -> [TileID] {
        var tiles = [centre]
        for dy in -radius...radius {
            for dx in -radius...radius where dx != 0 || dy != 0 {
                tiles.append(TileID(zoom: centre.zoom, x: centre.x + dx, y: centre.y + dy))
            }
        }
        return tiles
    }

    private func updateStreaming() {
        guard let route, let frame else { return }
        startTerrainPrefetch()
        updateOSM()
        updateWater()
        updateDetailMeshes()
        updateFarMeshes()
        let here = route.point(at: distance)
        let geo = frame.geo(east: here.x, north: here.y)

        var near = ringTiles(around: TileMath.tile(latitude: geo.latitude, longitude: geo.longitude, zoom: 14), radius: 1)
        for id in route.tiles(from: distance - 200, to: distance + 2200, frame: frame, zoom: 14) where !near.contains(id) { near.append(id) }
        near = Array(near.prefix(Self.maxNearTiles))
        let mid = ringTiles(around: TileMath.tile(latitude: geo.latitude, longitude: geo.longitude, zoom: 12), radius: 1)
        let far = ringTiles(around: TileMath.tile(latitude: geo.latitude, longitude: geo.longitude, zoom: 10), radius: 1)
        wantedMeshed = Set(near + mid + far)

        var fetch = wantedMeshed
        for id in wantedMeshed { fetch.insert(id.east); fetch.insert(id.south); fetch.insert(id.southEast) }
        let now = Date()
        for id in fetch {
            switch tileStatus[id] {
            case nil: startLoading(id)
            case .failed(let when)? where now.timeIntervalSince(when) > 8: startLoading(id)
            default: break
            }
        }

        // Forget what is no longer needed.
        let left = terrainEntities.keys.filter { !wantedMeshed.contains($0) }
        for id in left { removeTerrain(id) }
        if !left.isEmpty { cutCoarseTiles() }
        for id in Array(tileStatus.keys) where !fetch.contains(id) {
            tileStatus[id] = nil
            sampler?.tiles[id] = nil
        }

        // Build terrain tiles whose own heights and the heights of the tiles beside them are in (nearest levels first).
        // (Not before the land cover of the rider's own window is in, so that nothing has to be rebuilt right after.)
        let blocked = osmBlocksMeshing
        if !blocked {
            let wanted = near + mid + far
            for id in wanted.filter({ terrainEntities[$0] == nil }) + wanted.filter({ terrainEntities[$0] != nil && staleTerrain.contains($0) })
            where !meshing.contains(id) && meshing.count < 2 {
                if isReadyToMesh(id) { startMeshing(id) }
            }
            updateChunks()
            updateGrass()
        }
    }

    // MARK: OpenStreetMap land cover

    private var osmBlocksMeshing: Bool {
        guard let route else { return false }
        func settled(_ status: OSMStatus?) -> Bool {
            switch status {
            case .loaded?, .failed?: return true
            default: return false
            }
        }
        // The land cover window and the details piece under the rider are waited for, so that the ground, the trees and the houses are
        // not built twice: up to 45 s when the ride starts (or jumps), but only 8 s while riding. A ride at 70 km/h crosses a 1 km piece
        // in 51 s, so a slow server must not stop the rider (the waiting was 91 s in 10 minutes); what arrives later is built in again.
        let riding = terrainEntities.keys.contains { $0.zoom == 14 }
        let waitLimit: TimeInterval = riding ? 8 : 45
        if settled(osmStatus[OSMWindows.index(atDistance: distance, route: route)]),
           settled(osmDetailStatus[OSMDetails.index(atDistance: distance, route: route)]) {
            osmWaitStart = nil
            return false
        }
        let started = osmWaitStart ?? Date()
        osmWaitStart = started
        return Date().timeIntervalSince(started) < waitLimit
    }

    private enum OSMJob { case land(Int), detail(Int), roads(Int), stairs(Int) }

    /// Fetches the map data around the rider, one request at a time: the land cover window under the rider, the details (buildings, trees,
    /// streets, railways) of the piece under the rider, the next pieces ahead, then the land cover windows ahead.
    private func updateOSM() {
        guard let route, landCover != nil else { return }
        for status in osmStatus.values { if case .loading = status { return } }
        for status in osmDetailStatus.values { if case .loading = status { return } }
        for status in osmStairStatus.values { if case .loading = status { return } }
        let now = Date()
        var jobs: [OSMJob] = [.land(OSMWindows.index(atDistance: distance, route: route)), .detail(OSMDetails.index(atDistance: distance, route: route))]
        for j in OSMDetails.indices(route: route, from: distance, to: distance + 2500) { jobs.append(.detail(j)) }
        for k in OSMWindows.indices(route: route, from: distance - 500, to: distance + 6000) { jobs.append(.land(k)) }
        for k in OSMWindows.indices(route: route, from: distance - 500, to: distance + 4000) { jobs.append(.roads(k)) }
        for k in OSMStairWindows.indices(route: route, from: distance - 500, to: distance + 4000) { jobs.append(.stairs(k)) }
        var nearFailed = false
        for job in jobs {
            switch job {
            case .land(let k):
                switch osmStatus[k] {
                case nil:
                    startOSM(k)
                    return
                case .failed(let when)? where now.timeIntervalSince(when) > 45:
                    startOSM(k)
                    return
                case .failed?:
                    nearFailed = true
                default:
                    continue
                }
            case .detail(let j):
                switch osmDetailStatus[j] {
                case nil:
                    startDetail(j)
                    return
                case .failed(let when)? where now.timeIntervalSince(when) > 45:
                    startDetail(j)
                    return
                case .failed?:
                    nearFailed = true
                default:
                    continue
                }
            case .roads(let k):
                switch osmFarStatus[k] {
                case nil:
                    startFar(k)
                    return
                case .failed(let when)? where now.timeIntervalSince(when) > 45:
                    startFar(k)
                    return
                case .failed?:
                    nearFailed = true
                default:
                    continue
                }
            case .stairs(let k):
                switch osmStairStatus[k] {
                case nil:
                    startStairs(k)
                    return
                case .failed(let when)? where now.timeIntervalSince(when) > 45:
                    startStairs(k)
                    return
                case .failed?:
                    nearFailed = true
                default:
                    continue
                }
            }
        }
        // Everything near the rider is served: the rest of the course goes into the cache (not while a server keeps failing for the rider).
        if !nearFailed, let frame { prefetchOSMAhead(route: route, frame: frame) }
    }

    /// Builds the lake surfaces and river ribbons of the windows near the rider. A window is built again when terrain
    /// heights have arrived since a lake had to be left out.
    private func updateWater() {
        guard let route, let sampler else { return }
        // Water far behind is taken down (its map data stays).
        let wanted = Set(OSMWindows.indices(route: route, from: distance - 1000, to: distance + 3500))
        let here = route.point(at: distance)
        for k in Array(waterComplete.keys) where !wanted.contains(k) {
            let start = Double(k) * OSMWindows.length
            if SceneryDetail.passes(route: route, from: start, to: min(start + OSMWindows.length, route.totalMeters), within: SceneryDetail.waterReach,
                                    of: here) { continue }
            waterEntities[k]?.removeFromParent()
            waterEntities[k] = nil
            streamEntities[k]?.removeFromParent()
            streamEntities[k] = nil
            waterFords[k] = nil
            lakeBoats[k] = nil
            wakeMeshes[k] = nil
            lakeBirds[k] = nil
            lakeHerons[k] = nil
            windowLakes[k] = nil
            ringLakes[k] = nil
            ringPlace = nil
            windowIce[k] = nil
            reedBanks[k] = nil
            waterComplete[k] = nil
            waterTileCount[k] = nil
            waterPieceCount[k] = nil
            chunkTriangles[-1 - k] = nil
        }
        guard waterBuilding.isEmpty else { return }
        for k in OSMWindows.indices(route: route, from: distance - 1000, to: distance + 3500) {
            guard let data = osmWater[k], !(data.polygons.isEmpty && data.waterways.isEmpty) else { continue }
            // The houses near the lake come with the detail pieces: the water is built again when one more of them has arrived.
            let from = Double(k) * OSMWindows.length - 800, to = Double(k + 1) * OSMWindows.length + 800
            let pieces = OSMDetails.indices(route: route, from: max(from, 0), to: to).filter { osmDetailData[$0] != nil }
            // (And when another window has measured one of its lakes better.)
            let isShared = (windowLakes[k] ?? [:]).allSatisfy { key, level in lakeLevels[key].map { abs($0 - level) < 0.001 || abs($0 - level) >= WaterMesh.widestShare } ?? true }
            if isShared {
                if waterComplete[k] == true, waterPieceCount[k] == pieces.count { continue }
                if let seen = waterTileCount[k], seen == tilesArrived, waterPieceCount[k] == pieces.count { continue }
            }
            waterTileCount[k] = tilesArrived
            waterPieceCount[k] = pieces.count
            waterBuilding.insert(k)
            let snapshot = sampler
            let started = generation
            let serial = courseSerial
            let clip = OSMWindows.bounds(route: route, index: k, padding: 800), levelsNow = lakeLevels, isFrozen = model.settings.lakeIce && environment?.season == .winter
            let houses = pieces.compactMap { osmDetailData[$0] }.flatMap { $0.buildings.map { $0.ring } }
            // (No birds where the houses and piers are not known yet.)
            let piers = pieces.compactMap { osmDetailData[$0] }.flatMap { $0.piers.map(\.points) }
            let missing = OSMDetails.indices(route: route, from: max(from, 0), to: to).filter { osmDetailData[$0] == nil }.map { OSMDetails.bounds(route: route, index: $0) }
            let way = surfaces, land = landCover
            let start = Double(k) * OSMWindows.length, hasReeds = model.settings.reeds
            Task.detached(priority: .utility) {
                let levels = RoadLevels.make(route: route, landCover: land, from: start - 800, to: start + OSMWindows.length + 800) { snapshot.height(east: $0, north: $1) }
                let result = WaterMesh.build(data, clip: clip, buildings: houses, levels: levelsNow, crossings: .init(route: route, surfaces: way, levels: levels)) { east, north in snapshot.height(east: east, north: north) }
                let far = { route.distanceToRoute(east: $0, north: $1) }
                // Which of the lakes were measured on the finest ground: most of the shore near the way.
                let fine = Set(result.lakes.compactMap { lake -> LakeKey? in
                    let near = lake.ring.filter { $0.x > clip.minEast && $0.x < clip.maxEast && $0.y > clip.minNorth && $0.y < clip.maxNorth && route.distanceToRoute(east: $0.x, north: $0.y, limit: 300) < 300 }
                    return near.count >= 8 && near.count(where: { snapshot.nearHeight(east: $0.x, north: $0.y) != nil }) * 10 >= near.count * 9 ? lake.key : nil
                })
                let banks = hasReeds ? ReedBelt.useful(result.banks).filter { bank in
                    !houses.contains { PolygonTriangulator.contains($0, bank.place) } && land?.landClass(east: bank.place.x, north: bank.place.y) != .urban
                } : []
                let fleet = result.lakes.flatMap { LakeBoats.boats(on: $0, clip: clip, wayDistance: far) }
                let birds = WaterBirds.groups(banks: result.banks, lakes: result.lakes, houses: houses + piers, isKnown: { p in !missing.contains { p.x > $0.minEast && p.x < $0.maxEast && p.y > $0.minNorth && p.y < $0.maxNorth } }, heightAt: { snapshot.height(east: $0, north: $1) }, wayDistance: { route.distanceToRoute(east: $0, north: $1, limit: 200) })
                let waders = Herons.herons(banks: result.banks, birds: birds, houses: houses + piers, isKnown: { p in !missing.contains { p.x > $0.minEast && p.x < $0.maxEast && p.y > $0.minNorth && p.y < $0.maxNorth } }, heightAt: { snapshot.height(east: $0, north: $1) }, wayDistance: far)
                await self.finishWater(k, result, banks, fleet, birds, waders, fine, isFrozen ? [LakeIce.layer(result.mesh), LakeIce.rim(result.shore)] : [], started, serial)
            }
            return
        }
    }

    private func finishWater(_ k: Int, _ result: WaterMesh.Result, _ banks: [ReedBelt.Bank], _ fleet: [LakeBoats.Boat], _ birds: [WaterBirds.Group], _ waders: [Herons.Heron], _ fine: Set<LakeKey>, _ ice: [MeshData], _ started: Int, _ serial: Int) async {
        var orders: [MeshShaper.Order] = []
        if started == generation, serial == courseSerial {
            orders = [.init(mesh: result.mesh, name: "water \(k)", shaded: true, receives: true), .init(mesh: result.streams, name: "streams \(k)", facesSun: true),
                      .init(mesh: result.objects, name: "pipes \(k)", shaded: true, receives: true)]
            if model.settings.waterShine {
                let shines = await Task.detached(priority: .utility) { [WaterShine.layer(result.mesh, shore: result.shore), WaterShine.layer(result.streams)] }.value
                orders += [.init(mesh: shines[0], name: "shine water"), .init(mesh: shines[1], name: "shine streams")]
            }
        }
        if !orders.isEmpty {
            if model.settings.boats, model.settings.boatWakes { orders += fleet.enumerated().map { .init(mesh: BoatWake.mesh($1), name: "wake \($0)") } }
        }
        async let pictures: Void = orders.isEmpty ? () : prepare(streams: !result.streams.isEmpty)
        let made = await shaper.make(orders)
        await pictures
        enqueue("water \(k)") { [self] in
            waterBuilding.remove(k)
            guard started == generation, serial == courseSerial else { return }
            waterComplete[k] = result.skipped == 0
            waterEntities[k]?.removeFromParent()
            waterEntities[k] = nil
            waterFords[k] = result.fords
            lakeBoats[k] = fleet
            wakeMeshes[k] = Dictionary(fleet.enumerated().compactMap { n, boat in made["wake \(n)"].map { (boat.cell, $0) } }, uniquingKeysWith: { a, _ in a })
            lakeBirds[k] = birds
            lakeHerons[k] = waders
            // (The first level that was measured on fine ground counts for all windows of the lake.)
            for lake in result.lakes { if let key = lake.key, fine.contains(key), lakeLevels[key] == nil { lakeLevels[key] = lake.level } }
            windowLakes[k] = Dictionary(result.lakes.compactMap { lake in lake.key.map { ($0, lake.level) } }, uniquingKeysWith: { a, _ in a })
            ringLakes[k] = result.lakes
            ringPlace = nil
            waterBirdCheck = 0
            reedBanks[k] = banks.isEmpty ? nil : banks
            reedPlace = nil
            boatCheck = 0
            streamEntities[k]?.removeFromParent()
            streamEntities[k] = nil
            chunkTriangles[-1 - k] = result.mesh.triangleCount + result.streams.triangleCount + result.objects.triangleCount
            @MainActor func add(_ name: String, _ material: (any Material)?, haze: HazeKind) -> ModelEntity? {
                guard let material, let resource = made["\(name) \(k)"] else { return nil }
                let entity = ModelEntity(mesh: resource, materials: [material])
                registerHaze(entity, kind: haze)
                return entity
            }
            // What lies on the water goes away with it.
            @MainActor func addShine(_ name: String, to water: ModelEntity) {
                guard let resource = made["shine \(name)"] else { return }
                let layer = ModelEntity(mesh: resource, materials: [])
                layer.name = "shine"
                layer.components.set(DynamicLightShadowComponent(castsShadow: false))
                water.addChild(layer)
                shine(on: water)
            }
            // (Water would darken its own bed.)
            if let lakes = add("water", waterMaterial(band: 0), haze: .water) {
                lakes.components.set(DynamicLightShadowComponent(castsShadow: false))
                sceneryRoot.addChild(lakes)
                waterEntities[k] = lakes
                addShine("water", to: lakes)
                windowIce[k] = model.settings.lakeIce && environment?.season == .winter ? ice : nil
                if let layers = windowIce[k] { addIce(layers, to: lakes) }
            }
            if let streams = add("streams", streamMaterial(band: 0), haze: .stream) {
                receiveShadows(streams)
                sceneryRoot.addChild(streams)
                streamEntities[k] = streams
                addShine("streams", to: streams)
                if let mouths = add("pipes", objectMaterial, haze: .palette) { streams.addChild(mouths) }
            }
        }
    }

    private func startOSM(_ k: Int) {
        guard let route, let frame else { return }
        osmStatus[k] = .loading
        let serial = courseSerial
        let box = OSMWindows.box(route: route, index: k, frame: frame)
        let key = "\(courseKey)-w\(k)-v6"
        let snapshot = landCover
        let knownStreets = osmDetailData.values.flatMap { $0.streets.map(\.points) }
        Task {
            let data = await OverpassLoader.shared.load(key: key, south: box.south, west: box.west, north: box.north, east: box.east)
            var painted: (map: LandCoverMap, data: OSMData)?
            if let data, let snapshot {
                painted = await Task.detached(priority: .utility) { () -> (map: LandCoverMap, data: OSMData)? in
                    guard var parsed = OverpassParser.parse(data, frame: frame) else { return nil }
                    OverpassParser.dropEngulfing(&parsed.polygons, route: route)
                    var map = snapshot
                    map.paint(parsed)
                    Self.keepRoadsFree(of: &map, route: route, lines: parsed.roads.map(\.points) + knownStreets)
                    var water = OSMData()
                    water.polygons = parsed.polygons.filter { $0.landClass == .water }
                    water.waterways = parsed.waterways
                    water.rideWays = parsed.rideWays
                    return (map, water)
                }.value
            }
            self.finishOSM(k, painted?.map, painted?.data, serial)
        }
    }

    private func finishOSM(_ k: Int, _ map: LandCoverMap?, _ water: OSMData?, _ serial: Int) {
        guard serial == courseSerial else { return }
        guard let map else {
            osmStatus[k] = .failed(Date())
            return
        }
        landCover = map
        osmWater[k] = water
        windowWays[k] = water?.rideWays ?? []
        osmStatus[k] = .loaded
        invalidate(window: k)
        if let route { matchWays(pieces: (0..<OSMDetails.count(route: route)).filter { OSMWindows.index(atDistance: (Double($0) + 0.5) * OSMDetails.length, route: route) == k }) }
    }

    private func startDetail(_ j: Int) {
        guard let route, let frame else { return }
        osmDetailStatus[j] = .loading
        let serial = courseSerial
        let corridor = OSMDetails.corridor(route: route, index: j, frame: frame)
        let key = "\(courseKey)-d\(j)-v6"
        let snapshot = landCover
        let bounds = OSMDetails.bounds(route: route, index: j)
        Task {
            let data = await OverpassLoader.shared.loadDetails(key: key, corridor: corridor)
            var painted: (map: LandCoverMap, data: OSMData)?
            if let data, let snapshot {
                painted = await Task.detached(priority: .utility) { () -> (map: LandCoverMap, data: OSMData)? in
                    guard var parsed = OverpassParser.parse(data, frame: frame) else { return nil }
                    OverpassParser.dropEngulfing(&parsed.polygons, route: route)
                    var map = snapshot
                    map.paint(parsed)
                    Self.keepRoadsFree(of: &map, route: route, lines: parsed.streets.map(\.points))
                    // Trees are known along this piece now: no more guessed ones where the map shows no forest.
                    map.markSurveyed(minEast: bounds.minEast, minNorth: bounds.minNorth, maxEast: bounds.maxEast, maxNorth: bounds.maxNorth)
                    var keep = OSMData()
                    keep.buildings = parsed.buildings
                    keep.streets = parsed.streets
                    keep.rideWays = parsed.rideWays
                    keep.railways = parsed.railways
                    keep.bridges = parsed.bridges
                    keep.tunnels = parsed.tunnels
                    keep.barriers = parsed.barriers
                    keep.signs = parsed.signs
                    keep.wires = parsed.wires
                    keep.cliffs = parsed.cliffs
                    keep.boulders = parsed.boulders
                    keep.furniture = parsed.furniture
                    keep.landmarks = parsed.landmarks
                    keep.piers = parsed.piers
                    keep.destinations = parsed.destinations
                    keep.polygons = parsed.polygons.filter { $0.crop != nil }
                    return (map, keep)
                }.value
            }
            self.finishDetail(j, painted?.map, painted?.data, serial)
        }
    }

    /// Ice does not lie on a road: the cells along the ride route and the mapped roads and streets lose their glacier class.
    nonisolated private static func keepRoadsFree(of map: inout LandCoverMap, route: LocalRoute, lines: [[SIMD2<Double>]]) {
        map.clear(.glacier, alongRoute: route, radius: 12)
        for line in lines { map.clear(.glacier, near: line, radius: 10) }
    }

    private func finishDetail(_ j: Int, _ map: LandCoverMap?, _ data: OSMData?, _ serial: Int) {
        guard serial == courseSerial else { return }
        guard let map else {
            osmDetailStatus[j] = .failed(Date())
            return
        }
        landCover = map
        osmDetailData[j] = data
        osmDetailStatus[j] = .loaded
        detailWays[j] = data?.rideWays ?? []
        matchWays(pieces: [j - 1, j, j + 1])
        if data?.destinations.isEmpty == false {          // a board for a junction at its start may stand on the piece before
            detailComplete[j - 1] = nil
            detailTileCount[j - 1] = nil
        }
        // Road chunks of this piece built before its trees and land use were known are built again.
        let start = Double(j) * OSMDetails.length - 100, end = Double(j + 1) * OSMDetails.length + 100
        for (index, entities) in Array(chunks) {
            let middle = (Double(index) + 0.5) * Self.chunkLength
            guard middle >= start, middle <= end else { continue }
            for entity in entities { entity.removeFromParent() }
            chunks[index] = nil
            chunkTriangles[index] = nil
        }
    }

    // MARK: The surface of the ride's way

    /// Finds out in the background which ways of the map the route follows in some 1 km pieces (again when more of the map has arrived: a piece uses the
    /// ways of its neighbours too, and the forest of the land cover makes forest floor of an earth path).
    private func matchWays(pieces: [Int]) {
        guard let route else { return }
        let count = OSMDetails.count(route: route), perPiece = Int(OSMDetails.length / RouteSurfaces.sampleSpacing)
        let total = Int((route.totalMeters / RouteSurfaces.sampleSpacing).rounded(.up))
        let penalty = model.sport == .cycling ? 4.0 : 1.5
        let land = landCover, serial = courseSerial
        var jobs: [(piece: Int, range: Range<Int>, ways: [RideWay])] = []
        for j in pieces where j >= 0 && j < count && j * perPiece < total {
            // The detail answer knows every way, the land window only those with a surface.
            let window = windowWays[OSMWindows.index(atDistance: (Double(j) + 0.5) * OSMDetails.length, route: route)] ?? []
            let near = [j - 1, j, j + 1].compactMap { detailWays[$0] }.flatMap { $0 }
            let ways = detailWays[j] != nil ? near : window + near
            guard !ways.isEmpty else { continue }
            jobs.append((j, (j * perPiece)..<min((j + 1) * perPiece, total), ways))
        }
        guard !jobs.isEmpty else { return }
        let work = jobs
        Task {
            let found = await Task.detached(priority: .userInitiated) { () -> [(Int, [RouteSurfaces.Sample?])] in
                work.map { job in
                    (job.piece, RideWayMatcher.samples(route: route, indices: job.range, ways: job.ways, pathPenalty: penalty) {
                        land?.landClass(east: $0.x, north: $0.y) ?? .unknown
                    })
                }
            }.value
            guard serial == self.courseSerial else { return }
            for (piece, samples) in found { self.waySamples[piece] = samples }
            self.assembleSurfaces(rebuild: true)
        }
    }

    /// Puts the matched pieces together. With `rebuild`, the road chunks whose way looks different now and the fine terrain whose cut under the
    /// way has changed are built again, and the map objects beside them (a street that crosses a path runs on, one that meets a road gets a patch).
    private func assembleSurfaces(rebuild: Bool) {
        guard let route, let frame else { return }
        let total = Int((route.totalMeters / RouteSurfaces.sampleSpacing).rounded(.up)), perPiece = Int(OSMDetails.length / RouteSurfaces.sampleSpacing)
        var samples = [RouteSurfaces.Sample?](repeating: nil, count: total)
        for (piece, list) in waySamples {
            for (offset, sample) in list.enumerated() where piece * perPiece + offset < total { samples[piece * perPiece + offset] = sample }
        }
        let old = surfaces
        surfaces = RouteSurfaces(samples: samples, fallback: model.settings.surface)
        guard rebuild, surfaces != old else { return }
        for (index, entities) in Array(chunks) {
            let start = Double(index) * Self.chunkLength
            guard surfaces.differs(from: old, from: start, to: start + Self.chunkLength) else { continue }
            for entity in entities { entity.removeFromParent() }
            chunks[index] = nil
            chunkTriangles[index] = nil
        }
        grassObstacles = [:]
        // A chunk that is being built right now has the old profile: it is dropped when it is finished (`finishChunk`).
        for range in surfaces.changes(from: old, length: route.totalMeters) {
            for id in route.tiles(from: range.lowerBound - 30, to: range.upperBound + 30, frame: frame, zoom: 14)
                where terrainEntities[id] != nil || meshing.contains(id) { staleTerrain.insert(id) }
            for j in OSMDetails.indices(route: route, from: range.lowerBound, to: range.upperBound) {
                detailComplete[j] = nil
                detailTileCount[j] = nil
            }
            // Where a stream crosses the way, it may be waded now, or not any more.
            for k in Array(waterPieceCount.keys) where range.upperBound > Double(k) * OSMWindows.length - 800
                && range.lowerBound < Double(k + 1) * OSMWindows.length + 800 { waterPieceCount[k] = nil }
        }
    }

    // MARK: Other roads in the distance

    private func startFar(_ k: Int) {
        guard let route, let frame else { return }
        osmFarStatus[k] = .loading
        let serial = courseSerial
        let corridor = OSMWindows.corridor(route: route, index: k, frame: frame)
        let key = "\(courseKey)-r\(k)-v1"
        Task {
            let data = await OverpassLoader.shared.loadRoads(key: key, corridor: corridor)
            var streets: [OSMStreet]?
            if let data {
                streets = await Task.detached(priority: .utility) { () -> [OSMStreet]? in
                    OverpassParser.parse(data, frame: frame)?.streets
                }.value
            }
            self.finishFar(k, streets, serial)
        }
    }

    private func finishFar(_ k: Int, _ streets: [OSMStreet]?, _ serial: Int) {
        guard serial == courseSerial else { return }
        guard let streets else {
            osmFarStatus[k] = .failed(Date())
            return
        }
        osmFarStreets[k] = streets
        osmFarStatus[k] = .loaded
    }

    // MARK: Stairs

    private func startStairs(_ k: Int) {
        guard let route, let frame else { return }
        osmStairStatus[k] = .loading
        let serial = courseSerial
        let corridor = OSMStairWindows.corridor(route: route, index: k, frame: frame)
        let key = "\(courseKey)-s\(k)-v1"
        Task {
            let data = await OverpassLoader.shared.loadStairs(key: key, corridor: corridor)
            var pieces: [Int: [OSMStairs]]?
            if let data {
                pieces = await Task.detached(priority: .utility) { () -> [Int: [OSMStairs]]? in
                    OverpassParser.parse(data, frame: frame).map { OSMStairWindows.byPiece($0.stairs, route: route, window: k) }
                }.value
            }
            guard serial == self.courseSerial else { return }
            guard let pieces else {
                self.osmStairStatus[k] = .failed(Date())
                return
            }
            self.osmStairStatus[k] = .loaded
            // The details of these pieces are built again, with their stairs.
            for (j, stairs) in pieces {
                self.pieceStairs[j] = stairs
                self.detailComplete[j] = nil
                self.detailTileCount[j] = nil
            }
        }
    }

    /// Builds the roads of the distance (beyond the 280 m of the detail pieces) of the windows near the rider, as far as the finest terrain
    /// heights are loaded, and again when more tiles have arrived; windows far behind or ahead are taken down again.
    private func updateFarMeshes() {
        guard let route, let sampler else { return }
        let keep = Set(OSMWindows.indices(route: route, from: distance - 1500, to: distance + 3500))
        for k in Array(farEntities.keys) where !keep.contains(k) {
            farEntities[k]?.removeFromParent()
            farEntities[k] = nil
            farComplete[k] = nil
            farTileCount[k] = nil
            chunkTriangles[-20_000 - k] = nil
        }
        guard farBuilding.isEmpty, !waitsForRoads else { return }
        for k in keep.sorted() {
            guard let streets = osmFarStreets[k], !streets.isEmpty else { continue }
            if farComplete[k] == true { continue }
            if let seen = farTileCount[k], seen == tilesArrived { continue }
            farTileCount[k] = tilesArrived
            farBuilding.insert(k)
            let snapshot = sampler
            let started = generation
            let serial = courseSerial, snowLine = environment?.snowLine ?? .infinity
            Task.detached(priority: .utility) {
                _ = StreetTexture.pixels          // (baked here once and not on the main thread)
                let heightAt: (Double, Double) -> Double? = { east, north in snapshot.nearHeight(east: east, north: north) }
                let result = StreetMesh.build(streets: streets, railways: [], heightAt: heightAt, avoiding: route, reach: 0, limit: 2500,
                                              minimumDistance: 285, spacing: 12, drawsWhatIsKnown: true, textured: true, snowLine: snowLine)
                await self.finishFarMesh(k, result.roads, result.skipped, started, serial)
            }
            return
        }
    }

    private func finishFarMesh(_ k: Int, _ mesh: MeshData, _ skipped: Int, _ started: Int, _ serial: Int) async {
        let made = started == generation ? await shaper.make([.init(mesh: mesh, name: "roads \(k)", facesSun: true)]) : [:]
        enqueue("roads \(k)") { [self] in
            farBuilding.remove(k)
            guard started == generation, serial == courseSerial else { return }
            farComplete[k] = skipped == 0
            farEntities[k]?.removeFromParent()
            farEntities[k] = nil
            guard let entity = streetEntity(made["roads \(k)"]) else { return }
            farEntities[k] = entity
            chunkTriangles[-20_000 - k] = mesh.triangleCount
        }
    }

    /// The surfaces of streets from the map in the scene.
    private func streetEntity(_ resource: MeshResource?) -> ModelEntity? {
        guard let resource, let material = roadMaterial(.streets, band: 0) else { return nil }
        let entity = ModelEntity(mesh: resource, materials: [material])
        receiveShadows(entity)
        sceneryRoot.addChild(entity)
        registerHaze(entity, kind: .road(.streets))
        return entity
    }

    /// Builds the houses, streets, railways and platforms of the pieces near the rider (again when terrain heights have arrived since
    /// something had to be left out).
    private func updateDetailMeshes() {
        guard let route, let sampler else { return }
        guard !waitsForRoads else { return }
        // Pieces the rider has left behind are taken down. Their map data stays, so they are built again when the rider comes back.
        let wanted = Set(OSMDetails.indices(route: route, from: distance - 600, to: distance + 2500))
        let here = route.point(at: distance)
        for j in Array(detailComplete.keys) where !wanted.contains(j) {
            let start = Double(j) * OSMDetails.length
            if SceneryDetail.passes(route: route, from: start, to: min(start + OSMDetails.length, route.totalMeters), within: SceneryDetail.mapObjectReach,
                                    of: here) { continue }
            removeDetailMesh(j)
            detailComplete[j] = nil
            detailTileCount[j] = nil
        }
        guard detailBuilding.isEmpty else { return }
        for j in OSMDetails.indices(route: route, from: distance - 600, to: distance + 2500) {
            guard let data = osmDetailData[j], !(data.buildings.isEmpty && data.streets.isEmpty && data.railways.isEmpty && data.bridges.isEmpty
                                                 && data.barriers.isEmpty && data.signs.isEmpty && data.wires.isEmpty && data.cliffs.isEmpty && data.boulders.isEmpty && data.furniture.isEmpty && data.polygons.isEmpty && data.landmarks.isEmpty && data.piers.isEmpty && data.destinations.isEmpty && pieceStairs[j] == nil) else { continue }
            if detailComplete[j] == true { continue }
            if let seen = detailTileCount[j], seen == tilesArrived { continue }
            detailTileCount[j] = tilesArrived
            detailBuilding.insert(j)
            let snapshot = sampler
            let started = generation
            let serial = courseSerial
            // (The roads of the ride. Paths are narrower, but the streets that meet them are treated separately.)
            let roadWidth = Double((model.settings.surface.isPath ? .asphalt : model.settings.surface).width)
            let way = surfaces
            // (A junction just behind the end of the piece has its board on it.)
            let destinations = [j, j + 1].compactMap { osmDetailData[$0]?.destinations }.flatMap { $0 }
            let tint = Self.labelTint(environment), isNight = lampMaterial != nil, isFoggy = veilShare > 0.02, hasMoths = mothsFly, land = landCover, smokes = smokeAmount > 0, isWinter = environment?.season == .winter, hasIcicles = model.settings.icicles && isWinter
            let hasFountains = model.settings.fountains && environment.map { WaterJets.hasWater(season: $0.season) } ?? false
            let flights = pieceStairs[j] ?? [], snowLine = environment?.snowLine ?? .infinity
            Task.detached(priority: .utility) {
                // Where the finest heights are not in yet (after a jump along the course), the things stand on the coarse ground that is drawn there,
                // which can be metres off: such a piece counts as unfinished and is built again when more tiles have arrived.
                var coarse = 0
                let heightAt: (Double, Double) -> Double? = { east, north in
                    if let fine = snapshot.nearHeight(east: east, north: north) { return fine }
                    coarse += 1
                    return snapshot.height(east: east, north: north)
                }
                _ = StreetTexture.pixels          // (baked here once and not on the main thread)
                var mesh = MeshData(), extras = DetailExtras()
                let houses = BuildingMesh.build(data.buildings, heightAt: heightAt, avoiding: route, texturedWalls: true)
                mesh.append(houses.mesh)
                extras.homes = .init(houses.homes)
                if hasIcicles { let ice = Icicles.mesh(eaves: houses.eaves, near: route); mesh.append(ice); extras.icicles = ice.triangleCount / 4 }
                let streets = StreetMesh.build(streets: data.streets, railways: data.railways, heightAt: heightAt, avoiding: route, roadWidth: roadWidth,
                                               bridges: data.bridges, tunnels: data.tunnels, surfaces: way, textured: true, snowLine: snowLine)
                mesh.append(streets.mesh)
                let barriers = BarrierMesh.build(barriers: data.barriers, heightAt: heightAt, avoiding: route, roadClearance: roadWidth / 2 + 0.6)
                mesh.append(barriers.mesh)
                let signs = TrafficSignMesh.build(signs: data.signs, route: route, heightAt: heightAt)
                mesh.append(signs.mesh)
                let wires = WireMesh.build(wires: data.wires, heightAt: heightAt, avoiding: route)
                mesh.append(wires.mesh)
                let rocks = CliffMesh.build(cliffs: data.cliffs, boulders: data.boulders, heightAt: heightAt, avoiding: route)
                mesh.append(rocks.mesh)
                let furniture = FurnitureMesh.build(furniture: data.furniture, route: route, heightAt: heightAt, isWinter: isWinter)
                mesh.append(furniture.mesh)
                if hasFountains, !furniture.fountains.isEmpty {
                    extras.fountains = furniture.fountains.count
                    extras.moving.append((.fountain, WaterJets.mesh(.fountain, at: furniture.fountains)))
                }
                // (A lamp near the end of a piece is in the data of both.)
                let lamps = isNight ? furniture.lamps.filter { Int($0.along / OSMDetails.length) == j } : []
                var lampLight = MeshData()
                if let first = lamps.map(\.along).min(), let last = lamps.map(\.along).max() {
                    let levels = land.map { RoadLevels.make(route: route, landCover: $0, from: first - 300, to: last + 300, heightAt: { snapshot.height(east: $0, north: $1) }) } ?? RoadLevels()
                    lampLight = LampLight.mesh(lamps: lamps, route: route, surfaces: way, levels: levels, heightAt: heightAt)
                }
                let veil = isFoggy ? FogGlow.mesh(lamps: lamps, route: route) : MeshData()
                let moths = hasMoths ? Floaters.mesh(Floaters.moths(lamps: lamps)) : MeshData()
                let smoke = smokes ? ChimneySmoke.mesh(chimneys: houses.chimneys, near: route) : MeshData()
                let crops = CropMesh.build(fields: data.polygons, heightAt: heightAt, avoiding: route)
                mesh.append(crops.mesh)
                let landmarks = LandmarkMesh.build(landmarks: data.landmarks, route: route, spinning: true, heightAt: heightAt)
                mesh.append(landmarks.mesh)
                let crossings = LevelCrossingMesh.build(crossings: LevelCrossingMesh.crossings(railways: data.railways, route: route), route: route,
                                                        roadWidth: roadWidth, heightAt: heightAt)
                mesh.append(crossings.mesh)
                let piers = PierMesh.build(piers: data.piers, heightAt: heightAt)
                mesh.append(piers.mesh)
                let stairs = StairMesh.build(stairs: flights, route: route, surfaces: way, snowLine: snowLine, heightAt: heightAt)
                mesh.append(stairs.mesh)
                let start = Double(j) * OSMDetails.length
                let boards = DirectionSignMesh.build(boards: DirectionSignMesh.boards(destinations, route: route), in: start..<(start + OSMDetails.length), route: route,
                                                     surfaces: way, heightAt: heightAt)
                mesh.append(boards.mesh)
                let lettering = SignPainter.paint(signs.labels + furniture.labels + boards.labels, tint: tint)
                let skippedParts = houses.skipped + streets.skipped + barriers.skipped + signs.skipped + wires.skipped + rocks.skipped
                    + furniture.skipped + crops.skipped + landmarks.skipped + crossings.skipped + piers.skipped + stairs.skipped + boards.skipped + coarse
                await self.finishDetailMesh(j, mesh, streets.roads, houses.walls, landmarks.rotors, wires.lifts, stairs.climbs, furniture.lights, lampLight, veil, moths, landmarks.beacons, smoke, lettering, extras, flights, way, skippedParts,
                                            started, serial)
            }
            return
        }
    }

    private func removeDetailMesh(_ j: Int) {
        detailEntities[j]?.removeFromParent()
        detailEntities[j] = nil
        for entity in detailWallEntities[j] ?? [] { entity.removeFromParent() }
        detailWallEntities[j] = nil
        for rotor in detailRotors[j] ?? [] { rotor.entity.removeFromParent() }
        detailRotors[j] = nil
        for light in detailLights.removeValue(forKey: j) ?? [] { for lamp in light.lamps { lamp.removeFromParent() } }
        detailClimbs[j] = nil
        detailLamps.removeValue(forKey: j)?.removeFromParent()
        detailBeacons.removeValue(forKey: j)?.removeFromParent()
        for one in detailMoving.removeValue(forKey: j) ?? [] { one.entity.removeFromParent() }
        detailSmoke.removeValue(forKey: j)?.removeFromParent()
        detailLabels.removeValue(forKey: j)?.removeFromParent()
        if detailLifts.removeValue(forKey: j) != nil { assembleLifts() }
        detailExtras[j] = nil
        chunkTriangles[-10_000 - j] = nil
    }

    private func finishDetailMesh(_ j: Int, _ mesh: MeshData, _ streets: MeshData, _ walls: [Int: MeshData], _ rotors: [LandmarkMesh.Rotor], _ lifts: [LiftLine],
                                  _ climbs: [StairMesh.Climb], _ lights: [TrafficLight], _ lampLight: MeshData, _ veil: MeshData, _ moths: MeshData, _ beacons: [SIMD3<Float>], _ smoke: MeshData, _ lettering: SignPainter.Lettering?, _ extras: DetailExtras, _ flights: [OSMStairs], _ way: RouteSurfaces, _ skipped: Int, _ started: Int, _ serial: Int) async {
        var orders: [MeshShaper.Order] = []
        if started == generation, serial == courseSerial {
            let hasRelief = surfacesLit && model.settings.render.contains(.normals)
            orders = [.init(mesh: mesh, name: "details \(j)", shaded: true, receives: true), .init(mesh: streets, name: "streets \(j)", facesSun: true), .init(mesh: lampLight, name: "lamp light \(j)"),
                      .init(mesh: veil, name: "fog light \(j)"), .init(mesh: moths, name: "moths \(j)"), .init(mesh: smoke, name: "smoke \(j)")]
            if let lettering { orders.append(.init(mesh: lettering.mesh, name: "signs \(j)")) }
            orders += walls.map { .init(mesh: $1, name: "walls \(j) \($0)", receives: true, hasTangents: hasRelief) }
            orders += rotors.enumerated().map { .init(mesh: $1.mesh, name: "rotor \(j) \($0)", shaded: true) }
            orders += extras.moving.map { .init(mesh: $0.1, name: "\($0.0.rawValue) \(j)") }
            orders += Set(lifts.map(\.carrier)).filter { liftMeshes[$0] == nil }.map { .init(mesh: LiftLine.mesh($0), name: "lift \($0)", shaded: true) }
        }
        async let pictures: Void = orders.isEmpty ? () : prepare(roads: streets.isEmpty ? [] : [.streets], walls: walls.filter { !$1.isEmpty }.keys.sorted())
        let made = await shaper.make(orders)
        await pictures
        var signs: TextureResource?
        if !orders.isEmpty, let lettering { signs = try? await TextureResource(image: lettering.image, withName: nil, options: .init(semantic: .color, mipmapsMode: .allocateAndGenerateAll)) }
        enqueue("details \(j)") { [self] in
            detailBuilding.remove(j)
            guard started == generation, serial == courseSerial else { return }
            detailComplete[j] = skipped == 0
            // Stairs or the kind of the way became known while this was being built: it is built once more.
            let start = Double(j) * OSMDetails.length
            if flights != pieceStairs[j] ?? [] || surfaces.differs(from: way, from: start, to: start + OSMDetails.length) {
                detailComplete[j] = nil
                detailTileCount[j] = nil
            }
            removeDetailMesh(j)
            detailExtras[j] = extras
            var triangles = 0
            if let objectMaterial, let resource = made["details \(j)"] {
                let entity = ModelEntity(mesh: resource, materials: [objectMaterial])
                sceneryRoot.addChild(entity)
                detailEntities[j] = entity
                registerHaze(entity, kind: .palette)
                castSoftly(entity, mesh)
                triangles += mesh.triangleCount
            }
            // The walls: one entity per wall colour, with the tiled texture of that colour (brick, stone, boards, plaster ...).
            var wallEntities: [ModelEntity] = []
            for (index, wallMesh) in walls.sorted(by: { $0.key < $1.key }) where !wallMesh.isEmpty {
                guard let material = wallMaterial(index, band: 0), let resource = made["walls \(j) \(index)"] else { continue }
                let entity = ModelEntity(mesh: resource, materials: [material])
                entity.name = "wall \(index)"
                sceneryRoot.addChild(entity)
                wallEntities.append(entity)
                registerHaze(entity, kind: .wall(index))
                castSoftly(entity, wallMesh)
                triangles += wallMesh.triangleCount
            }
            // (Taken down together with the walls.)
            if let entity = streetEntity(made["streets \(j)"]) {
                wallEntities.append(entity)
                triangles += streets.triangleCount
            }
            detailWallEntities[j] = wallEntities
            // Turning blades: a mesh around the hub in an entity of its own, placed at the hub and turned about the axis of the rotor in `updateRotors`.
            var spinning: [SpinningRotor] = []
            if let objectMaterial {
                for (n, rotor) in rotors.enumerated() where !rotor.mesh.isEmpty {
                    guard let resource = made["rotor \(j) \(n)"] else { continue }
                    let entity = ModelEntity(mesh: resource, materials: [objectMaterial])
                    entity.position = rotor.pivot
                    sceneryRoot.addChild(entity)
                    registerHaze(entity, kind: .palette)
                    spinning.append(SpinningRotor(entity: entity, axis: rotor.axis, radiansPerSecond: rotor.radiansPerSecond))
                    triangles += rotor.mesh.triangleCount
                }
            }
            detailRotors[j] = spinning
            if !climbs.isEmpty { detailClimbs[j] = climbs }
            if !lights.isEmpty { addLights(lights, j) }
            if let signs, let mesh = made["signs \(j)"] { addLettering(signs, mesh, j) }
            if let lampMaterial, let resource = made["lamp light \(j)"] {
                let entity = ModelEntity(mesh: resource, materials: [lampMaterial])
                sceneryRoot.addChild(entity)
                detailLamps[j] = entity
                if let ball = made["fog light \(j)"] {
                    let glow = ModelEntity(mesh: ball, materials: veilMaterial.map { [$0] } ?? [])
                    glow.name = "veil"
                    glow.isEnabled = veilMaterial != nil          // (without a material it would be drawn in stripes)
                    entity.addChild(glow)
                }
                if let swarm = made["moths \(j)"] {
                    let around = ModelEntity(mesh: swarm, materials: floaterGraphs[.moths].map { [$0] } ?? [])
                    around.name = "moths"
                    around.isEnabled = floaterGraphs[.moths] != nil
                    around.model?.boundsMargin = 2
                    entity.addChild(around)
                }
                triangles += lampLight.triangleCount
            }
            addBeacons(beacons, j)
            for (kind, mesh) in extras.moving {
                guard let entity = addMoving(kind, made["\(kind.rawValue) \(j)"]) else { continue }
                detailMoving[j, default: []].append((kind, entity))
                triangles += mesh.triangleCount
            }
            if let resource = made["smoke \(j)"] {
                let entity = ModelEntity(mesh: resource, materials: [])
                entity.model?.boundsMargin = ChimneySmoke.margin
                entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                sceneryRoot.addChild(entity)
                detailSmoke[j] = entity
                show(smokeOf: entity)
                triangles += smoke.triangleCount
            }
            if !lifts.isEmpty {
                detailLifts[j] = lifts
                for carrier in Set(lifts.map(\.carrier)) where liftMeshes[carrier] == nil { liftMeshes[carrier] = made["lift \(carrier)"] }
                assembleLifts()
            }
            if triangles > 0 { chunkTriangles[-10_000 - j] = triangles } else { chunkTriangles[-10_000 - j] = nil }
        }
    }

    /// Water of fountains and sprinklers, laundry. It stays hidden until its material is loaded.
    private func addMoving(_ kind: MovingKind, _ resource: MeshResource?) -> ModelEntity? {
        guard let resource else { return nil }
        let entity = ModelEntity(mesh: resource, materials: [])
        entity.model?.boundsMargin = kind.margin
        entity.components.set(DynamicLightShadowComponent(castsShadow: false))
        sceneryRoot.addChild(entity)
        show(kind, on: entity)
        loadMoving(kind)
        return entity
    }

    private func removeYard(_ j: Int) {
        guard let yard = yards.removeValue(forKey: j) else { return }
        yard.stands?.removeFromParent()
        for one in yard.moving { one.entity.removeFromParent() }
    }

    private func updateYards(dt: Double) {
        // (They come in softly, once the materials are there.)
        for (j, yard) in yards where yard.clear < 1 && (movingProblem != nil || yard.moving.allSatisfy { $0.entity.isEnabled }) {
            let clear = min(yard.clear + Float(dt) / 1.5, 1)
            yards[j]?.clear = clear
            for entity in [yard.stands].compactMap({ $0 }) + yard.moving.map(\.entity) { setClear(entity, clear) }
        }
        yardCheck -= dt
        guard yardCheck <= 0, !yardBuilding, let route, let sampler, let environment, let land = landCover else { return }
        yardCheck = 0.6
        let weather = model.settings.weather.precipitation
        let wishes = YardLife.Wishes(sprinklers: model.settings.sprinklers && WaterJets.sprinkle(season: environment.season, sunElevation: environment.sunElevation, precipitation: weather),
                                     laundry: model.settings.laundry && YardLife.hangsOut(season: environment.season, sunElevation: environment.sunElevation, precipitation: weather), scarecrows: model.settings.scarecrows)
        let wanted = OSMDetails.indices(route: route, from: distance - 300, to: distance + 900)
        for j in Array(yards.keys) where !wanted.contains(j) { removeYard(j) }
        guard wishes.sprinklers || wishes.laundry || wishes.scarecrows, objectMaterial != nil else { return }
        // (The land and the houses have to be known first.)
        guard let j = wanted.first(where: { j in
            guard yards[j].map({ $0.isOpen && $0.tiles != tilesArrived }) ?? true, osmDetailData[j] != nil else { return false }
            let start = Double(j) * OSMDetails.length
            return [start + 1, min(start + OSMDetails.length, route.totalMeters) - 1].allSatisfy { if case .loaded? = osmStatus[OSMWindows.index(atDistance: $0, route: route)] { true } else { false } }
        }), let data = osmDetailData[j] else { return }
        yardBuilding = true
        let started = generation, serial = courseSerial, tiles = tilesArrived, season = environment.season, way = surfaces
        // (Houses of the next piece can stand near too.)
        let houses = [j - 1, j, j + 1].compactMap { osmDetailData[$0] }.flatMap(\.buildings).map(\.ring)
        Task {
            let piece = await Task.detached(priority: .utility) {
                let ground = YardLife.Ground(landClass: { land.landClass(east: $0.x, north: $0.y) }, houses: houses, streets: data.streets.map(\.points), rows: data.polygons.filter { $0.crop != nil }.map(\.ring),
                                             heightAt: { east, north in sampler.nearHeight(east: east, north: north).map { $0 - way.trench(route: route, east: east, north: north) } })
                return YardLife.piece(route: route, from: Double(j) * OSMDetails.length, to: Double(j + 1) * OSMDetails.length, season: season, seed: 7, wishes: wishes, homes: data.buildings.filter(\.isHome).map(\.ring), on: ground)
            }.value
            let made = started == generation ? await shaper.make([.init(mesh: piece.mesh, name: "yards", shaded: true, receives: true),
                                                                  .init(mesh: piece.water, name: MovingKind.sprinkler.rawValue), .init(mesh: piece.laundry, name: MovingKind.laundry.rawValue)]) : [:]
            yardBuilding = false
            guard started == generation, serial == courseSerial else { return }
            let clear = yards[j]?.clear ?? 0          // (one that is made again does not fade in again)
            removeYard(j)
            var yard = Yard(sprinklers: piece.sprinklers, lines: piece.lines, scarecrows: piece.scarecrows, tiles: tiles, isOpen: piece.isOpen, clear: clear)
            if let objectMaterial, let resource = made["yards"] {
                let entity = ModelEntity(mesh: resource, materials: [objectMaterial])
                sceneryRoot.addChild(entity)
                registerHaze(entity, kind: .palette)
                castSoftly(entity, piece.mesh)
                yard.stands = entity
            }
            for kind in [MovingKind.sprinkler, .laundry] { if let entity = addMoving(kind, made[kind.rawValue]) { yard.moving.append((kind, entity)) } }
            for entity in [yard.stands].compactMap({ $0 }) + yard.moving.map(\.entity) { setClear(entity, clear) }
            yards[j] = yard
        }
    }

    private func show(_ kind: MovingKind, on entity: ModelEntity) {
        entity.isEnabled = false
        guard var material = movingGraphs[kind], let environment else { return }
        do {
            try material.setParameter(name: WaterJetGraph.Input.light.rawValue, value: .float(SunLight.linear(SunLight.unlitFactor(elevation: environment.sunElevation))))
            entity.model?.materials = [material]
            entity.isEnabled = true
        } catch { movingProblem = String(describing: error) }
    }

    private func loadMoving(_ kind: MovingKind) {
        guard movingGraphs[kind] == nil, movingProblem == nil, movingLoading.insert(kind).inserted else { return }
        Task {
            do {
                let graph = kind.graph
                var material = try await ShaderGraphMaterial(named: graph.path, from: Data(graph.text.utf8))
                material.writesDepth = kind == .laundry
                material.faceCulling = .none
                movingGraphs[kind] = material
                for one in Array(detailMoving.values.joined()) + yards.values.flatMap(\.moving) where one.kind == kind { show(kind, on: one.entity) }
            } catch { movingProblem = String(describing: error) }
            movingLoading.remove(kind)
        }
    }

    /// How bright the lettering is: as the boards it stands on.
    private static func labelTint(_ environment: LiveEnvironment?) -> Double {
        environment.map { Double(SunLight.unlitFactor(elevation: $0.sunElevation)) } ?? 1
    }

    /// The lamps shine by themselves: the same colours by day and at night.
    private func addLights(_ lights: [TrafficLight], _ j: Int) {
        let colours: [UIColor] = [UIColor(red: 1, green: 0.12, blue: 0.08, alpha: 1), UIColor(red: 1, green: 0.72, blue: 0.05, alpha: 1), UIColor(red: 0.1, green: 0.95, blue: 0.45, alpha: 1)]
        let mesh = MeshResource.generateSphere(radius: 0.085), materials = colours.map { UnlitMaterial(color: $0) }
        detailLights[j] = lights.map { light in
            (light, TrafficLight.Lamp.allCases.map { lamp in
                let entity = ModelEntity(mesh: mesh, materials: [materials[lamp.rawValue]])
                entity.position = light.place(lamp)
                entity.isEnabled = false
                sceneryRoot.addChild(entity)
                return entity
            })
        }
    }

    private func updateLights() {
        for (light, lamps) in detailLights.values.joined() {
            let phase = light.phase(rider: distance)
            for lamp in TrafficLight.Lamp.allCases {
                let on = TrafficLight.shines(lamp, in: phase)
                if lamps[lamp.rawValue].isEnabled != on { lamps[lamp.rawValue].isEnabled = on }
            }
        }
    }

    private func addLettering(_ texture: TextureResource, _ mesh: MeshResource, _ j: Int) {
        var material = UnlitMaterial()
        material.color = .init(tint: .white, texture: .init(texture))
        let entity = ModelEntity(mesh: mesh, materials: [material])
        sceneryRoot.addChild(entity)
        detailLabels[j] = entity
    }

    /// Marks the finest terrain tiles inside a window as out of date and removes the road chunks there, so that they are built again with
    /// the new land cover.
    private func invalidate(window k: Int) {
        guard let route, let frame else { return }
        let b = OSMWindows.bounds(route: route, index: k)
        func inside(_ east: Double, _ north: Double) -> Bool { east >= b.minEast && east <= b.maxEast && north >= b.minNorth && north <= b.maxNorth }
        for id in Set(terrainEntities.keys).union(meshing) where id.zoom == 14 {
            let g = TileMath.coordinate(pixelX: Double(id.x * 256 + 128), pixelY: Double(id.y * 256 + 128), zoom: id.zoom)
            let c = frame.local(latitude: g.latitude, longitude: g.longitude)
            if inside(c.x, c.y) { staleTerrain.insert(id) }
        }
        for (index, entities) in Array(chunks) {
            let p = route.point(at: (Double(index) + 0.5) * Self.chunkLength)
            if inside(p.x, p.y) {
                for entity in entities { entity.removeFromParent() }
                chunks[index] = nil
                chunkTriangles[index] = nil
            }
        }
    }

    private func isLoaded(_ id: TileID) -> Bool { if case .loaded? = tileStatus[id] { return true } else { return false } }

    private func isSettled(_ id: TileID) -> Bool {
        switch tileStatus[id] {
        case .loaded?, .failed?: return true
        default: return false
        }
    }

    private func isReadyToMesh(_ id: TileID) -> Bool {
        isLoaded(id) && isSettled(id.east) && isSettled(id.south) && isSettled(id.southEast)
    }

    private func startLoading(_ id: TileID) {
        tileStatus[id] = .loading
        let currentGeneration = generation
        Task {
            let tile = await TerrainTileLoader.shared.load(id)
            self.finishLoading(id, tile, currentGeneration)
        }
    }

    private func finishLoading(_ id: TileID, _ tile: HeightTile?, _ loadedGeneration: Int) {
        // The generation changes on a new course; heights stay valid, so a late tile is still kept.
        _ = loadedGeneration
        if let tile {
            sampler?.tiles[id] = tile
            tilesArrived += 1
            tileStatus[id] = .loaded
        } else {
            tileStatus[id] = .failed(Date())
        }
    }

    // MARK: Terrain tiles

    private func startMeshing(_ id: TileID) {
        guard let sampler, let frame, let environment, let ring = Self.rings[id.zoom], let tile = sampler.tiles[id] else { return }
        meshing.insert(id)
        staleTerrain.remove(id)
        let snapshot = sampler
        let flip = model.settings.flipV
        let step = sampler.steps[id.zoom] ?? 2
        let started = generation
        // Where the tile's height pixels lie on the ground (local metres), for the land cover lookup.
        func local(_ x: Int, _ y: Int) -> SIMD2<Double> {
            let g = TileMath.coordinate(pixelX: Double(x), pixelY: Double(y), zoom: id.zoom)
            return frame.local(latitude: g.latitude, longitude: g.longitude)
        }
        let pixelOrigin = local(id.x * 256, id.y * 256)
        let pixelEast = (local(id.x * 256 + 256, id.y * 256) - pixelOrigin) / 256
        let pixelSouth = (local(id.x * 256, id.y * 256 + 256) - pixelOrigin) / 256
        let land = landCover
        // The finest terrain is lowered a little along the route so that its triangles do not cover the road.
        let routeForHeights = route
        let way = surfaces
        let zoom = id.zoom
        let alpineGlow = model.settings.alpineGlow
        Task.detached(priority: .userInitiated) {
            func raw(_ gx: Int, _ gy: Int) -> Float {
                if let h = snapshot.pixelHeight(zoom: zoom, gx: gx, gy: gy) { return h }
                let x = min(max(gx - id.x * 256, 0), 255), y = min(max(gy - id.y * 256, 0), 255)
                return tile.heights[y * 256 + x]
            }
            func drawn(_ gx: Int, _ gy: Int) -> Float {
                let height = raw(gx, gy)
                guard zoom == 14, let routeForHeights else { return height }
                let position = pixelOrigin + pixelEast * Double(gx - id.x * 256) + pixelSouth * Double(gy - id.y * 256)
                return height - Float(way.trench(route: routeForHeights, east: position.x, north: position.y))
            }
            let mesh: TerrainTileMesh
            if zoom < 14 {
                mesh = .coarse(CoarseMesh(tile: id, step: step, frame: frame, skirt: ring.skirt, flipV: flip, heightAt: drawn))
            } else if let detail = snapshot.detail {
                mesh = .fine(TerrainMesh.build(tile: id, detail: detail, frame: frame, skirt: ring.skirt, flipV: flip, heightAt: drawn))
            } else {
                mesh = .fine(TerrainMesh.build(tile: id, step: step, frame: frame, baseHeight: 0, skirt: ring.skirt, flipV: flip, heightAt: drawn))
            }
            let centre = TileMath.coordinate(pixelX: Double(id.x * 256 + 128), pixelY: Double(id.y * 256 + 128), zoom: id.zoom)
            let merc = TileMath.mercatorMetersPerPixel(zoom: id.zoom)
            var bake = GroundBakeSettings(environment: environment, metersPerPixel: TileMath.metersPerPixel(latitude: centre.latitude, zoom: id.zoom),
                                          noiseOriginX: Double(id.x * 256) * merc, noiseOriginY: Double(id.y * 256) * merc, noiseStep: merc,
                                          haze: ring.haze, stride: ring.textureStride, landCover: land, pixelOrigin: pixelOrigin,
                                          pixelEast: pixelEast, pixelSouth: pixelSouth)
            bake.alpineGlow = alpineGlow
            if zoom == 12, let routeForHeights {
                bake.hazeAt = { CoarseTerrain.middleHaze(full: ring.haze, distanceToRoute: routeForHeights.farDistance(east: $0.x, north: $0.y)) }
                bake.seenFrom = { max(routeForHeights.farDistance(east: $0.x, north: $0.y), 1400) }
            }
            var detail = 1
            if zoom == 12, let routeForHeights {
                // The part of the tile that is nearest to the route decides.
                let places = (0...4).flatMap { row in (0...4).map { pixelOrigin + pixelEast * Double($0 * 64) + pixelSouth * Double(row * 64) } }
                detail = CoarseTerrain.textureDetail(distanceToRoute: places.map { routeForHeights.farDistance(east: $0.x, north: $0.y) }.min() ?? 0)
            }
            var mask: [UInt8]? = zoom == 14 ? [] : nil
            let pixels = GroundBaker.bakeRefined(heights: tile.heights, size: 256, factor: detail, settings: bake, mask: &mask)
            await self.finishMeshing(id, mesh, pixels, mask, size: 256 * detail / ring.textureStride, started)
        }
    }

    /// Without this the last pixels of a tile mix with those of its opposite side (a bright or dark line along the border).
    private static let repeatSampler: MaterialParameters.Texture.Sampler = {
        let d = MTLSamplerDescriptor()
        d.minFilter = .linear
        d.magFilter = .linear
        d.mipFilter = .linear
        d.maxAnisotropy = 8
        d.sAddressMode = .repeat
        d.tAddressMode = .repeat
        return .init(d)
    }()
    private static let edgeSampler: MaterialParameters.Texture.Sampler = {
        let descriptor = MTLSamplerDescriptor()
        descriptor.minFilter = .linear
        descriptor.magFilter = .linear
        descriptor.mipFilter = .linear
        descriptor.maxAnisotropy = 8
        descriptor.sAddressMode = .clampToEdge
        descriptor.tAddressMode = .clampToEdge
        return MaterialParameters.Texture.Sampler(descriptor)
    }()

    private func finishMeshing(_ id: TileID, _ built: TerrainTileMesh, _ pixels: [UInt8], _ mask: [UInt8]?, size: Int, _ started: Int) async {
        // What takes long is made on other threads; the new tile then takes the place of the old one in one frame, together with its neighbours.
        var ready: (cover: CoarseTerrain.Cover?, triangles: Int, mesh: MeshResource?, ground: TextureResource, mask: TextureResource?)?
        if started == generation, wantedMeshed.contains(id) {
            do {
                let cover: CoarseTerrain.Cover?, mesh: MeshData
                switch built {
                case .fine(let fine): (cover, mesh) = (nil, fine)
                case .coarse(let coarse):
                    let now = CoarseTerrain.Cover(of: id) { terrainEntities[$0] != nil }, snapshot = sampler
                    (cover, mesh) = (now, await Task.detached(priority: .utility) { coarse.cut(cover: now) { snapshot?.pixelHeight(zoom: id.zoom + 2, gx: $0, gy: $1) } }.value)
                }
                let hasMask = id.zoom == 14 && model.settings.groundDetail, alpha = softShadows
                let resource = await shaper.make([.init(mesh: mesh, name: "terrain", facesSun: id.zoom == 14)])["terrain"]
                let ground = try await loadTexture(rgba: pixels, width: size, height: size, mipmaps: true)
                var maskTexture: TextureResource?
                if hasMask, let mask { maskTexture = try await loadTexture(rgba: mask, width: size, height: size, mipmaps: true, alpha: alpha, isData: true) }
                ready = (cover, mesh.triangleCount, resource, ground, maskTexture)
            } catch { model.errorText = "Terrain tile \(id.path): \(error.localizedDescription)" }
        }
        enqueue("terrain \(id.path)") { [self] in
            meshing.remove(id)
            guard started == generation, wantedMeshed.contains(id), var ready else { return }
            do {
                if case .coarse(let coarse) = built {
                    let cover = CoarseTerrain.Cover(of: id) { terrainEntities[$0] != nil }
                    if cover != ready.cover {          // (a finer tile came or went meanwhile)
                        let mesh = cut(coarse, id, cover)
                        ready.triangles = mesh.triangleCount
                        ready.mesh = mesh.isEmpty ? nil : try MeshResource.generate(from: [descriptor(mesh, name: "terrain \(id.path)")])
                    }
                    coarseTiles[id] = (coarse, cover)
                }
                let texture = ready.ground
                let surface = MaterialParameters.Texture(texture, sampler: Self.edgeSampler)
                let material: any Material
                if id.zoom == 14 {
                    if let mask = ready.mask { groundTextures[id] = (texture, mask) }
                    material = detailedGround(id) ?? groundMaterial(tint: 1, texture: surface)
                } else {
                    var coarse = UnlitMaterial()
                    coarse.color = .init(tint: .white, texture: surface)
                    coarseMaterials[id] = coarse
                    material = coarseGround(id) ?? coarse
                }
                let entity = ModelEntity()
                if let mesh = ready.mesh { entity.model = ModelComponent(mesh: mesh, materials: [material]) }
                if id.zoom == 14 { receiveShadows(entity) }
                terrainEntities[id]?.removeFromParent()                 // the tile with the old land cover
                terrainRoot.addChild(entity)
                terrainEntities[id] = entity
                terrainTriangles[id] = ready.triangles
                if id.zoom == 14 {
                    groundPictures[id] = GroundPicture(size: size, pixels: pixels)
                    groundSerial += 1
                    if let route, let frame {
                        for k in Array(grassPieces.keys) where route.tiles(from: Double(k) * GrassMesh.length - 20, to: Double(k + 1) * GrassMesh.length + 20, frame: frame,
                                                                           zoom: 14, sampleEvery: 20).contains(id) { grassPieces[k]?.isStale = true }
                    }
                }
                cutCoarseTiles()
            } catch {
                model.errorText = "Terrain tile \(id.path): \(error.localizedDescription)"
            }
        }
    }

    private func cut(_ coarse: CoarseMesh, _ id: TileID, _ cover: CoarseTerrain.Cover) -> MeshData {
        coarse.cut(cover: cover) { [sampler] in sampler?.pixelHeight(zoom: id.zoom + 2, gx: $0, gy: $1) }
    }

    /// Cuts the coarse tiles whose finer tiles have changed, in the same frame in which those came or went.
    private func cutCoarseTiles() {
        for (id, tile) in Array(coarseTiles) {
            let cover = CoarseTerrain.Cover(of: id) { terrainEntities[$0] != nil }
            guard cover != tile.cover, let entity = terrainEntities[id] else { continue }
            let mesh = cut(tile.mesh, id, cover)
            if mesh.isEmpty {
                entity.model = nil
            } else if let material: any Material = coarseGround(id) ?? coarseMaterials[id], let resource = try? MeshResource.generate(from: [descriptor(mesh, name: "terrain \(id.path)")]) {
                entity.model = ModelComponent(mesh: resource, materials: [material])
            } else { continue }
            coarseTiles[id] = (tile.mesh, cover)
            terrainTriangles[id] = mesh.triangleCount
        }
    }

    private func removeTerrain(_ id: TileID) {
        terrainEntities[id]?.removeFromParent()
        terrainEntities[id] = nil
        terrainTriangles[id] = nil
        coarseTiles[id] = nil
        coarseMaterials[id] = nil
        groundPictures[id] = nil
        groundTextures[id] = nil
        staleTerrain.remove(id)
    }

    // MARK: Leaves and wind

    private func loadPlantMaterials() {
        guard plantGraphs == nil, plantLoadingSince == nil, plantProblem == nil else { return }
        plantLoadingSince = Date()
        let soft = softShadows
        Task {
            do {
                let pixels = await Task.detached { PlantDetail.pattern() }.value
                let unlit = try await ShaderGraphMaterial(named: PlantGraph.materialPath, from: Data(PlantGraph.usda().utf8))
                let lit = try await ShaderGraphMaterial(named: PlantGraph.materialPath, from: Data(PlantGraph.usda(lit: true, soft: soft).utf8))
                plantTextures = (try makeTexture(rgba: PlantDetail.kinds(), width: ObjectPalette.count, height: 1, mipmaps: false, isData: true),
                                 try makeTexture(rgba: pixels, width: PlantDetail.size, height: PlantDetail.size, mipmaps: true, isData: true))
                guard soft == softShadows else { plantLoadingSince = nil; return loadPlantMaterials() }
                plantGraphs = (unlit, lit)
            } catch { plantProblem = String(describing: error) }
            plantLoadingSince = nil
        }
    }

    /// The material of the plants for a fog band (-1: without fog); `nil` when it is switched off, not there yet or cannot be used.
    private func plantMaterial(band: Int) -> (any Material)? {
        guard model.settings.treeDetail, let plantGraphs, let plantTextures, plantProblem == nil, let environment else { return nil }
        let fogged = band >= 0 && band < hazeAmounts.count && environment.sky.hasObjectHaze, key = fogged ? band : -1
        if let cached = plantMaterials[key] { return cached }
        let isLit = shadowShare > 0 && !fogged
        var material = isLit ? plantGraphs.lit : plantGraphs.unlit
        let table = colourTable(environment)
        func set(_ input: PlantGraph.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
        func row(_ pixels: [UInt8]) throws -> MaterialParameters.Value {
            .textureResource(try makeTexture(rgba: Array(pixels.prefix(ObjectPalette.count * 4)), width: ObjectPalette.count, height: 1, mipmaps: false))
        }
        do {
            if isLit {
                // (The second row of both tables: things that the sun lights.)
                let tables = ObjectPalette.shadowTable(table, share: surfacesLit ? 1 : shadowShare), second = ObjectPalette.count * 4
                try set(.colours, row(Array(tables.sunlit.dropFirst(second))))
                try set(.glow, row(Array(tables.glow.dropFirst(second))))
            } else {
                try set(.colours, row(fogged ? HazeTint.apply(rgba: table, colour: hazeColour, amount: hazeAmounts[band]) : table))
            }
            try set(.kinds, .textureResource(plantTextures.kinds))
            try set(.pattern, .textureResource(plantTextures.pattern))
            try set(.strength, .float(fogged ? 1 - hazeAmounts[band] : 1))
            try set(.wind, .float(model.settings.weather.grassSway))
            try setCloudShade(on: &material)
            if isLit { try setSoftShadows(on: &material) }
        } catch {
            plantProblem = String(describing: error)
            return nil
        }
        plantMaterials[key] = material
        return material
    }

    // MARK: The road from close by

    private func loadRoadMaterials() {
        guard roadGraphs == nil, roadLoadingSince == nil, roadProblem == nil else { return }
        roadLoadingSince = Date()
        let finish = finish, mirrors = roadMirrors, soft = softShadows
        Task {
            do {
                let wantsRelief = finish.contains(.relief) && roadRelief == nil
                let (pixels, relief) = await Task.detached { SurfaceRelief.road(relief: wantsRelief) }.value
                if let relief { roadRelief = try await reliefTextures(relief) }
                let unlit = try await ShaderGraphMaterial(named: RoadGraph.materialPath, from: Data(RoadGraph.usda(finish: finish, mirrors: mirrors).utf8))
                let lit = try await ShaderGraphMaterial(named: RoadGraph.materialPath, from: Data(RoadGraph.usda(lit: true, finish: finish, mirrors: mirrors, soft: soft).utf8))
                let ragged = try? await ShaderGraphMaterial(named: RoadGraph.materialPath, from: Data(RoadGraph.usda(lit: soft, ragged: true, finish: finish, soft: soft).utf8))
                // (Another finish was chosen meanwhile.)
                guard finish == self.finish, mirrors == roadMirrors, soft == softShadows else { roadLoadingSince = nil; return loadRoadMaterials() }
                raggedRoad = ragged
                roadPattern = try await loadTexture(rgba: pixels, width: RoadDetail.size, height: RoadDetail.size, mipmaps: true, isData: true)
                roadGraphs = (unlit, lit)
                roadMaterials = [:]
                await prepare(roads: Set(plainRoads.filter { $0.0.parent != nil }.map { $0.1 }))
                for (entity, look) in plainRoads where entity.parent != nil {
                    if let material = roadMaterial(look, band: max(hazeTargets[ObjectIdentifier(entity)]?.band ?? 0, 0)) { entity.model?.materials = [material] }
                }
            } catch { roadProblem = String(describing: error) }
            plainRoads = []
            roadLoadingSince = nil
        }
    }

    /// The material of a road with chippings, cracks and rings of the rain over its picture; `nil` when it is switched off, not there yet or does not suit.
    private func detailedRoad(_ look: RoadLook, _ texture: TextureResource, band: Int) -> (any Material)? {
        let surface = look.surface
        guard model.settings.roadDetail, let roadGraphs, let roadPattern, roadProblem == nil, let environment else { return nil }
        // (Natural paths have no chippings and no cracks; they need the graph only for the shadows of clouds, the light in trodden snow, the mud and the shine.)
        let suits = RoadDetail.suits(surface)
        guard suits || softShadows || ((cloudShadeAmount > 0 || finish.contains(.noise) || finish.contains(.roughness) || (look.snowy && finish.contains(.snowGlow))) && shadowShare == 0) else { return nil }
        guard var material = !suits ? raggedRoad : shadowShare > 0 ? roadGraphs.lit : roadGraphs.unlit else { return nil }
        let clear = environment.sky.hasObjectHaze && band < hazeAmounts.count ? 1 - hazeAmounts[band] : 1, shares = suits ? RoadDetail.shares(surface) * clear : .zero
        func set(_ input: RoadGraph.Input, _ value: Float) throws { try material.setParameter(name: input.rawValue, value: .float(value)) }
        do {
            try material.setParameter(name: RoadGraph.Input.base.rawValue, value: .textureResource(texture))
            try material.setParameter(name: RoadGraph.Input.pattern.rawValue, value: .textureResource(roadPattern))
            try set(.light, SunLight.linear(SunLight.unlitFactor(elevation: environment.sunElevation)))
            try set(.chips, shares.x)
            try set(.cracks, shares.y)
            try set(.stones, shares.z)
            try set(.rain, suits && model.settings.weather.precipitation == .rain ? 1 : 0)
            if shadowShare > 0 { try set(.glow, 1 - shadowShare) }
            try setFinish(on: &material, kind: surface.finishCode)
            try setRoughness(on: &material, look: look, clear: clear)
            try setCloudShade(on: &material)
            if roadMirrors, suits { try setWetSky(on: &material) }
            try setSoftShadows(on: &material)
            return material
        } catch {
            roadProblem = String(describing: error)
            return nil
        }
    }

    /// The pictures of the sky for a wet road with its details.
    private func setWetSky(on material: inout ShaderGraphMaterial) throws {
        guard let mirrorSky else { return }
        func set(_ input: ReflectionGraph.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: ReflectionGraph.wetRoadPrefix + input.rawValue, value: value) }
        try set(.sky, .textureResource(mirrorSky.sky))
        try set(.clouds, .textureResource(mirrorSky.clouds ?? mirrorSky.sky))
        try set(.cloudShare, .float(mirrorSky.clouds == nil ? 0 : 1))
        try set(.cloudTurn, .float(Float(cloudAngle / (2 * .pi))))
    }

    // MARK: The ground from close by

    private func loadGroundMaterials() {
        guard groundMaterials == nil, !groundLoading, groundProblem == nil else { return }
        groundLoading = true
        let finish = finish, soft = softShadows
        Task {
            do {
                let wantsRelief = finish.contains(.relief) && groundRelief == nil
                let (pixels, relief) = await Task.detached { SurfaceRelief.ground(relief: wantsRelief) }.value
                if let relief { groundRelief = try await reliefTextures(relief) }
                let unlit = try await ShaderGraphMaterial(named: GroundGraph.materialPath, from: Data(GroundGraph.usda(finish: finish).utf8))
                let lit = try await ShaderGraphMaterial(named: GroundGraph.materialPath, from: Data(GroundGraph.usda(lit: true, finish: finish, soft: soft).utf8))
                guard finish == self.finish, soft == softShadows else { groundLoading = false; return loadGroundMaterials() }
                groundPattern = try makeTexture(rgba: pixels, width: GroundDetail.size, height: GroundDetail.size, mipmaps: true, isData: true)
                groundMaterials = (unlit, lit)
                for (id, entity) in terrainEntities { if let material = detailedGround(id) { entity.model?.materials = [material] } }
            } catch { groundProblem = String(describing: error) }
            groundLoading = false
        }
    }

    /// The material of a fine tile with grain, stones and rock layers; `nil` when it is switched off, not there yet or cannot be used.
    private func detailedGround(_ id: TileID) -> (any Material)? {
        guard model.settings.groundDetail, let groundMaterials, let groundPattern, let textures = groundTextures[id], groundProblem == nil else { return nil }
        var material = shadowShare > 0 ? groundMaterials.lit : groundMaterials.unlit
        let centre = TileMath.coordinate(pixelX: Double(id.x * 256 + 128), pixelY: Double(id.y * 256 + 128), zoom: id.zoom)
        let repeats = GroundDetail.repeats(tileMeters: 256 * TileMath.metersPerPixel(latitude: centre.latitude, zoom: id.zoom))
        func set(_ input: GroundGraph.Input, _ value: MaterialParameters.Value) throws { try material.setParameter(name: input.rawValue, value: value) }
        do {
            try set(.base, .textureResource(textures.base))
            try set(.mask, .textureResource(textures.mask))
            try set(.pattern, .textureResource(groundPattern))
            try set(.flatRepeats, .float(repeats.flat))
            try set(.faceRepeats, .float(repeats.face))
            try set(.strength, .float(1))
            if shadowShare > 0 { try set(.glow, .float(1 - shadowShare)) }
            try setFinish(on: &material, kind: 0)
            try setRoughness(on: &material, look: nil)
            if let sky = environment?.sky, let ring = Self.rings[id.zoom] {
                try set(.fog, .float(sky.hasObjectHaze ? Float(sky.fog) : 0))
                try set(.fogLength, .float(Float(sky.hazeLength)))
                try set(.fogBaked, .float(min(sky.haze(base: ring.haze), 0.9)))
                try set(.fogColour, .simd3Float(hazeColour))
            }
            try setSnow(on: &material)
            try setCloudShade(on: &material)
            if shadowShare > 0 { try setSoftShadows(on: &material) }
            return material
        } catch {
            groundProblem = String(describing: error)
            return nil
        }
    }

    // MARK: Snow that settles

    /// Only with the material of the ground that can show it; in winter there is snow already.
    private var snowSettles: Bool {
        guard let environment else { return false }
        return model.settings.settlingSnow && model.settings.groundDetail && groundMaterials != nil && groundProblem == nil
            && model.settings.weather.precipitation == .snow && environment.season != .winter && environment.sky.hasObjectHaze
    }

    private func setSnow(on material: inout ShaderGraphMaterial, linear: Bool = false) throws {
        guard snowStep > 0, let environment else { return }
        let colour = SettlingSnow.colour(light: SunLight.unlitFactor(elevation: environment.sunElevation))
        if linear {
            try material.setParameter(name: GrassGraph.snowInput, value: .float(SettlingSnow.amount(step: snowStep)))
            try material.setParameter(name: GrassGraph.snowColourInput, value: .color(CGColor(srgbRed: CGFloat(colour.x), green: CGFloat(colour.y), blue: CGFloat(colour.z), alpha: 1)))
        } else {
            try material.setParameter(name: GroundGraph.Input.snow.rawValue, value: .float(SettlingSnow.amount(step: snowStep)))
            try material.setParameter(name: GroundGraph.Input.snowColour.rawValue, value: .simd3Float(colour))
        }
    }

    /// A coarse tile with snow on it (the material of the fine ones without its detail) or with shadows of clouds; `nil` when it has neither.
    private func coarseGround(_ id: TileID) -> (any Material)? {
        if snowStep == 0, cloudShadeAmount > 0, var far = farGraph, farProblem == nil, let picture = coarseMaterials[id]?.color.texture?.resource {
            do {
                try far.setParameter(name: FarGroundGraph.Input.base.rawValue, value: .textureResource(picture))
                try setCloudShade(on: &far)
                return far
            } catch { farProblem = String(describing: error) }
        }
        guard snowStep > 0, let groundMaterials, let groundPattern, let picture = coarseMaterials[id]?.color.texture?.resource else { return nil }
        if plainMask == nil { plainMask = try? makeTexture(rgba: [128, 0, 0, 255], width: 1, height: 1, mipmaps: false, isData: true) }
        guard let plainMask else { return nil }
        var material = groundMaterials.unlit
        do {
            try material.setParameter(name: GroundGraph.Input.base.rawValue, value: .textureResource(picture))
            try material.setParameter(name: GroundGraph.Input.mask.rawValue, value: .textureResource(plainMask))
            try material.setParameter(name: GroundGraph.Input.pattern.rawValue, value: .textureResource(groundPattern))
            try material.setParameter(name: GroundGraph.Input.strength.rawValue, value: .float(0))
            if let sky = environment?.sky, let ring = Self.rings[id.zoom] {
                // (The fog of the picture is under the snow now, so the snow needs its own.)
                try material.setParameter(name: GroundGraph.Input.fog.rawValue, value: .float(Float(sky.fog)))
                try material.setParameter(name: GroundGraph.Input.fogLength.rawValue, value: .float(Float(sky.hazeLength)))
                try material.setParameter(name: GroundGraph.Input.fogBaked.rawValue, value: .float(min(sky.haze(base: ring.haze), 0.9)))
                try material.setParameter(name: GroundGraph.Input.fogColour.rawValue, value: .simd3Float(hazeColour))
            }
            try setSnow(on: &material)
            try setCloudShade(on: &material)
            return material
        } catch { return nil }
    }

    /// The next step of the snow. Everything that is drawn gets its new material bit by bit, some of it in each frame.
    private func updateSnow(dt: Double) {
        guard isShown, snowSettles else { return }
        snowClock += dt
        let step = SettlingSnow.step(seconds: snowClock)
        guard step > snowStep, let environment, let base = objectMaterial as? UnlitMaterial else { return }
        snowStep = step
        let started = generation
        enqueue("snow") { [self] in if started == generation { buildHazeMaterials(environment, base: base) } }
        for id in Array(terrainEntities.keys) {
            enqueue("snow") { [self] in
                guard started == generation, let entity = terrainEntities[id], entity.model != nil, let material = id.zoom == 14 ? detailedGround(id) : coarseGround(id) else { return }
                entity.model?.materials = [material]
            }
        }
        for key in Array(hazeTargets.keys) {
            enqueue("snow") { [self] in
                guard started == generation, var target = hazeTargets[key], target.entity.parent != nil else { return }
                target.band = -1
                applyHaze(&target)
                hazeTargets[key] = target
            }
        }
        for k in Array(grassPieces.keys) {
            enqueue("snow") { [self] in
                guard started == generation, let entity = grassPieces[k]?.entity, var material = entity.model?.materials.first as? ShaderGraphMaterial else { return }
                try? setSnow(on: &material, linear: true)
                entity.model?.materials = [material]
            }
        }
    }

    // MARK: Grass beside the way

    private func loadGrassMaterials() {
        guard grassMaterials == nil, !grassLoading, grassProblem == nil else { return }
        grassLoading = true
        let soft = softShadows
        Task {
            do {
                var unlit = try await ShaderGraphMaterial(named: GrassGraph.materialPath, from: Data(GrassGraph.usda().utf8))
                var lit = try await ShaderGraphMaterial(named: GrassGraph.materialPath, from: Data(GrassGraph.usda(lit: true, soft: soft).utf8))
                unlit.faceCulling = .none
                lit.faceCulling = .none
                guard soft == softShadows else { grassLoading = false; return loadGrassMaterials() }
                grassMaterials = (unlit, lit)
            } catch { grassProblem = String(describing: error) }
            grassLoading = false
        }
    }

    private func grassMaterial(_ texture: TextureResource) -> any Material {
        if let grassMaterials {
            var material = shadowShare > 0 ? grassMaterials.lit : grassMaterials.unlit
            do {
                try material.setParameter(name: GrassGraph.textureInput, value: .textureResource(texture))
                try material.setParameter(name: GrassGraph.windInput, value: .float(model.settings.weather.grassSway))
                if shadowShare > 0 { try material.setParameter(name: GrassGraph.glowInput, value: .float(1 - shadowShare)) }
                try setSnow(on: &material, linear: true)
                try setCloudShade(on: &material)
                if shadowShare > 0 { try setSoftShadows(on: &material) }
                return material
            } catch { grassProblem = String(describing: error) }
        }
        let still = groundMaterial(tint: 1, texture: .init(texture, sampler: Self.edgeSampler))
        if var plain = still as? UnlitMaterial { plain.faceCulling = .none; return plain }
        if var lit = still as? PhysicallyBasedMaterial { lit.faceCulling = .none; return lit }
        return still
    }

    /// Keeps the pieces near the rider, builds one more when one is missing or out of date (the old one stays until the new one is ready).
    private func updateGrass() {
        guard model.settings.denseGrass, let route, let frame, let sampler, let environment else { return }
        loadGrassMaterials()
        guard !grassLoading else { return }
        let first = Int(max(0, distance - GrassMesh.behind) / GrassMesh.length)
        let last = Int(min(distance + GrassMesh.ahead, route.totalMeters - 0.01) / GrassMesh.length)
        guard last >= first else { return }
        for (k, piece) in grassPieces where k < first || k > last {
            piece.entity?.removeFromParent()
            grassPieces[k] = nil
        }
        guard !grassBuilding else { return }
        func known(_ k: Int) -> (j: Int, details: OSMData?, land: OSMData?) {
            let middle = (Double(k) + 0.5) * GrassMesh.length, j = OSMDetails.index(atDistance: middle, route: route)
            return (j, osmDetailData[j], osmWater[OSMWindows.index(atDistance: middle, route: route)])
        }
        let now = Date(), current = min(max(first, Int(distance / GrassMesh.length)), last)
        let order = Array(current...last) + Array(first..<current)
        func isDue(_ k: Int) -> Bool {
            if let retry = grassRetryAfter[k], retry > now { return false }
            guard let piece = grassPieces[k] else { return true }
            let data = known(k)
            return piece.isStale || piece.hasDetails != (data.details != nil) || piece.hasLand != (data.land != nil)
        }
        guard let k = order.first(where: { grassPieces[$0] == nil && isDue($0) }) ?? order.first(where: isDue) else { return }
        let data = known(k), hasDetails = data.details != nil, hasLand = data.land != nil
        var ready: GrassMesh.Obstacles?
        if let made = grassObstacles[data.j], made.hasDetails == hasDetails, made.hasLand == hasLand { ready = made.obstacles }
        grassPieces[k]?.isStale = false
        grassBuilding = true
        let params = SceneryParams(season: environment.season, latitude: environment.latitude, baseHeight: 0, surface: model.settings.surface, seed: 7,
                                   density: model.settings.plantDensity, surfaces: surfaces, isWet: model.settings.weather.precipitation == .rain)
        let pictures = groundPictures, snapshot = sampler, land = landCover, started = generation, serial = courseSerial, way = surfaces, ground = groundSerial
        Task.detached(priority: .utility) {
            let began = Date()
            let obstacles = ready ?? GrassMesh.Obstacles(details: data.details, land: data.land, route: route, surfaces: way)
            let piece = GrassMesh.build(route: route, index: k, params: params, landCover: land, obstacles: obstacles,
                                        heightAt: { snapshot.nearHeight(east: $0, north: $1) }) { east, north in
                let g = frame.geo(east: east, north: north), p = TileMath.pixel(latitude: g.latitude, longitude: g.longitude, zoom: 14)
                let x = Int(floor(p.x / 256)), y = Int(floor(p.y / 256))
                return pictures[TileID(zoom: 14, x: x, y: y)]?.colour(p.x / 256 - Double(x), p.y / 256 - Double(y))
            }
            await self.finishGrass(k, piece, GrassPiece(hasDetails: hasDetails, hasLand: hasLand), data.j, obstacles, way, ground, Date().timeIntervalSince(began), started, serial)
        }
    }

    private func finishGrass(_ k: Int, _ built: GrassMesh.Piece?, _ state: GrassPiece, _ j: Int, _ obstacles: GrassMesh.Obstacles, _ way: RouteSurfaces,
                             _ ground: Int, _ seconds: Double, _ started: Int, _ serial: Int) async {
        guard started == generation, serial == courseSerial else { return }          // (`rebuildAll` has cleared `grassBuilding`)
        grassMilliseconds = max(grassMilliseconds, seconds * 1000)
        if way == surfaces { grassObstacles = grassObstacles.filter { abs($0.key - j) <= 1 }; grassObstacles[j] = (state.hasDetails, state.hasLand, obstacles) }
        guard let built else {
            grassBuilding = false
            grassRetryAfter[k] = Date().addingTimeInterval(1.5)          // the ground there is not drawn yet
            return
        }
        let made = await shaper.make([.init(mesh: built.mesh, name: "grass", facesSun: true)])
        enqueue("grass \(k)") { [self] in
            guard started == generation else { return }          // (the next one may be in work already)
            grassBuilding = false
            var state = state
            state.isStale = way != surfaces || ground != groundSerial
            grassRetryAfter[k] = nil
            grassPieces[k]?.entity?.removeFromParent()
            if !built.mesh.isEmpty, let texture = try? makeTexture(rgba: built.pixels, width: GrassMesh.textureWidth, height: GrassMesh.textureHeight, mipmaps: false),
               let mesh = made["grass"] {
                let entity = ModelEntity(mesh: mesh, materials: [grassMaterial(texture)])
                receiveShadows(entity)
                sceneryRoot.addChild(entity)
                state.entity = entity
                state.triangles = built.mesh.triangleCount
            }
            grassPieces[k] = state
        }
    }

    // MARK: Work queue

    /// Creating meshes and textures has to happen on the main thread. To keep a frame short, finished work waits here and
    /// is applied in small portions (about 4 ms per frame) instead of all at once.
    private func enqueue(_ label: String = "work", _ work: @escaping () -> Void) {
        pendingApply.append(work)
        pendingLabels.append(label)
    }

    /// Runs queued jobs for about 4 ms a frame; a single job can take longer (a big mesh in a Debug build), which stalls that frame, so the
    /// slowest job is remembered and shown in the report.
    private func runPendingWork() {
        guard !pendingApply.isEmpty else { return }
        let started = CACurrentMediaTime()
        while !pendingApply.isEmpty {
            let jobStart = CACurrentMediaTime()
            let label = pendingLabels.isEmpty ? "work" : pendingLabels.removeFirst()
            pendingApply.removeFirst()()
            let took = (CACurrentMediaTime() - jobStart) * 1000
            jobsRun += 1
            if took > slowestJobMs { slowestJobMs = took; slowestJobLabel = label }
            let kind = String(label.prefix { !$0.isNumber }).trimmingCharacters(in: .whitespaces), old = jobTimes[kind] ?? (0, 0, 0)
            jobTimes[kind] = (old.count + 1, old.sum + took, max(old.longest, took))
            workDone.append((kind, took))
            if CACurrentMediaTime() - started > 0.004 { break }
        }
    }

    // MARK: Road, rails, plants (route chunks)

    private func updateChunks() {
        guard let route, let environment else { return }
        // The plants wait a moment for their material (their coordinates belong to it), the ride does not wait for long.
        if let since = plantLoadingSince ?? roadLoadingSince, Date().timeIntervalSince(since) < 4 { return }
        let first = Int(max(0, distance - Self.lookBehind) / Self.chunkLength)
        let last = Int(min(distance + Self.lookAhead, route.totalMeters) / Self.chunkLength)
        for (k, entities) in chunks where k < first || k > last {
            for entity in entities { entity.removeFromParent() }
            chunks[k] = nil
            chunkTriangles[k] = nil
        }
        if !chunkBuilding.isEmpty, let began = chunkBuildStarted, Date().timeIntervalSince(began) > 30 {
            chunkBuilding = []                       // a build that never reported back must not block the others for ever
            chunkBuildStarted = nil
            chunkFailures += 1
        }
        guard chunkBuilding.isEmpty else { return }
        // The chunk under the rider first, then ahead, then behind.
        guard last >= first else { return }
        let current = min(max(first, Int(distance / Self.chunkLength)), last)
        let order: [Int] = Array(current...last) + Array(first..<current)
        for k in order where chunks[k] == nil {
            if let retry = chunkRetryAfter[k], retry > Date() { continue }
            startChunk(k, environment: environment)
            break
        }
    }

    private func startChunk(_ k: Int, environment: LiveEnvironment) {
        guard let route, let sampler else { return }
        chunkBuilding.insert(k)
        chunkBuildStarted = Date()
        let params = SceneryParams(season: environment.season, latitude: environment.latitude, baseHeight: 0, surface: model.settings.surface,
                                   seed: 7, density: model.settings.plantDensity, surfaces: surfaces,
                                   isWet: model.settings.weather.precipitation == .rain, movesHerds: model.settings.movingHerds)
        let start = Double(k) * Self.chunkLength
        let end = min(start + Self.chunkLength, route.totalMeters)
        let flip = model.settings.flipV
        let snapshot = sampler
        let started = generation
        let land = landCover
        Task.detached(priority: .userInitiated) {
            let data = SceneryChunk.build(route: route, from: start, to: end, params: params, flipV: flip, landCover: land) { east, north in
                snapshot.nearHeight(east: east, north: north)
            }
            await self.finishChunk(k, data, params.surfaces, started)
        }
    }

    private func finishChunk(_ k: Int, _ data: SceneryChunkData?, _ way: RouteSurfaces, _ started: Int) async {
        guard let data else {
            chunkBuilding.remove(k)
            chunkFailures += 1
            if started == generation { chunkRetryAfter[k] = Date().addingTimeInterval(1.5) }      // terrain under the road is not in yet
            return
        }
        var orders: [MeshShaper.Order] = []
        let detailed = started == generation && plantMaterial(band: -1) != nil
        if started == generation {
            orders = data.roads.enumerated().map { .init(mesh: $1.mesh, name: "road \($0)", facesSun: true) }
            orders += [.init(mesh: data.rails, name: "rails", shaded: true, receives: true), .init(mesh: data.puddles, name: "puddles", shaded: true, receives: true),
                       .init(mesh: data.objects, name: "near plants", shaded: true, receives: true, trees: detailed ? data.trees : nil),
                       .init(mesh: data.distant, name: "distant plants", shaded: true, receives: true, trees: detailed ? data.distantTrees : nil)]
        }
        // (The road first: the ride may wait for it.)
        async let pictures: Void = orders.isEmpty ? () : prepare(roads: Set(data.roads.map { RoadLook(surface: $0.surface, snowy: $0.snowy) }), priority: .userInitiated)
        let made = await shaper.make(orders, priority: .userInitiated)
        await pictures
        enqueue("road chunk \(k)") { [self] in
            chunkBuilding.remove(k)
            guard started == generation else { return }
            // Built with a way that is out of date: it is built again.
            let start = Double(k) * Self.chunkLength
            guard !surfaces.differs(from: way, from: start, to: start + Self.chunkLength) else { return }
            // (The leaves came or went meanwhile: the coordinates of these plants belong to the other material.)
            guard detailed == (plantMaterial(band: -1) != nil) else { return }
            applyChunk(k, data, made)
        }
    }

    private func applyChunk(_ k: Int, _ data: SceneryChunkData, _ made: [String: MeshResource]) {
        var entities: [ModelEntity] = []
        func add(_ name: String, _ material: any Material, haze: HazeKind) {
            var isPalette = false
            switch haze {
            case .palette, .water: isPalette = true
            case .road, .wall, .stream, .plants: break
            }
            guard let resource = made[name] else { return }
            let entity = ModelEntity(mesh: resource, materials: [material])
            if !isPalette { receiveShadows(entity) }
            sceneryRoot.addChild(entity)
            entities.append(entity)
            registerHaze(entity, kind: haze)
        }
        for (n, piece) in data.roads.enumerated() {
            let look = RoadLook(surface: piece.surface, snowy: piece.snowy)
            if let material = roadMaterial(look, band: 0) { add("road \(n)", material, haze: .road(look)) }
        }
        if let objectMaterial {
            add("rails", objectMaterial, haze: .palette)
        }
        if !data.puddles.isEmpty, let material = waterMaterial(band: 0) { add("puddles", material, haze: .water) }
        chunks[k] = entities
        puddlePlaces[k] = model.settings.render.contains(.particles) && !data.puddles.isEmpty ? PuddleMesh.places(data.puddles) : nil
        leafTrees[k] = data.leafTrees.isEmpty ? nil : data.leafTrees
        snowTrees[k] = data.snowTrees.isEmpty ? nil : data.snowTrees
        removeHerd(k)
        herds[k] = data.herds.isEmpty ? nil : data.herds
        herdCheck = 0
        var plants = ChunkPlants(showsNear: chunkIsNear(k, wasNear: false), nearTriangles: data.objects.triangleCount,
                                 distantTriangles: data.distant.triangleCount, otherTriangles: data.road.triangleCount + data.rails.triangleCount)
        if plants.showsNear { plants.near = addPlants(made["near plants"], data.objects, k) } else { plants.distant = addPlants(made["distant plants"], data.distant, k, isDistant: true, moving: data.movingIndices) }
        chunkPlants[k] = plants
        countTriangles(k)
        // The other mesh is a job of its own, so that one frame does not have to upload both. (A chunk that is built again comes later in
        // the queue, so what is found here is still this one.)
        let started = generation
        enqueue("plants \(k)") { [self] in
            guard started == generation, chunks[k] != nil, var plants = chunkPlants[k] else { return }
            if plants.showsNear { plants.distant = addPlants(made["distant plants"], data.distant, k, isDistant: true, moving: data.movingIndices) } else { plants.near = addPlants(made["near plants"], data.objects, k) }
            (plants.showsNear ? plants.distant : plants.near)?.isEnabled = false
            chunkPlants[k] = plants
        }
    }

    private func addPlants(_ resource: MeshResource?, _ mesh: MeshData, _ k: Int, isDistant: Bool = false, moving: [Range<Int>] = []) -> ModelEntity? {
        guard let objectMaterial, let resource else { return nil }
        let detailed = plantMaterial(band: -1)
        let entity = ModelEntity(mesh: resource, materials: [detailed ?? objectMaterial])
        sceneryRoot.addChild(entity)
        chunks[k]?.append(entity)
        registerHaze(entity, kind: detailed == nil ? .palette : .plants)
        if softShadows {
            // (The simpler plants throw the shadows, also while the others are shown: so nothing changes in them when the rider comes near.)
            if isDistant {
                // (Without the animals that walk about in the other mesh.)
                var still = mesh
                for range in moving.reversed() { still.indices.removeSubrange(range) }
                castSoftly(entity, still, isRigid: false)
            } else { entity.components.set(DynamicLightShadowComponent(castsShadow: false)) }
        }
        return entity
    }

    private func chunkIsNear(_ k: Int, wasNear: Bool) -> Bool {
        guard let route else { return true }
        let start = Double(k) * Self.chunkLength
        return SceneryDetail.isNear(route: route, from: start, to: min(start + Self.chunkLength, route.totalMeters), rider: route.point(at: distance), wasNear: wasNear)
    }

    /// Shows the full plants of the chunks near the rider and the reduced ones of the others.
    private func updateChunkDetail() {
        for (k, old) in chunkPlants {
            guard chunks[k] != nil else { chunkPlants[k] = nil; continue }
            guard let near = old.near, let distant = old.distant else { continue }          // the second mesh is not uploaded yet
            let showsNear = chunkIsNear(k, wasNear: old.showsNear)
            guard showsNear != old.showsNear else { continue }
            near.isEnabled = showsNear
            distant.isEnabled = !showsNear
            chunkPlants[k]?.showsNear = showsNear
            herdCheck = 0          // (its animals come or go in the same frame)
            countTriangles(k)
        }
    }

    private func countTriangles(_ k: Int) {
        guard let plants = chunkPlants[k] else { return }
        chunkTriangles[k] = plants.otherTriangles + (plants.showsNear ? plants.nearTriangles : plants.distantTriangles)
    }

    // MARK: Helpers

    /// Makes meshes for the light of now (see there; also on other threads).
    private var shaper: MeshShaper { MeshShaper(shadowShare: shadowShare, surfacesLit: surfacesLit, sun: environment?.sunDirection, flipV: model.settings.flipV) }

    private func descriptor(_ data: MeshData, name: String, shaded: Bool = false, facesSun: Bool = false, receives: Bool = false) -> MeshDescriptor {
        shaper.descriptor(data, name: name, shaded: shaded, facesSun: facesSun, receives: receives)
    }

    private func figureDescriptor(_ data: MeshData, name: String) -> MeshDescriptor { shaper.figure(data, name: name) }

    private struct TextureFailure: LocalizedError { var errorDescription: String? { "Could not create a texture." } }

    /// Like `makeTexture`, without holding up the main thread.
    private func loadTexture(rgba: [UInt8], width: Int, height: Int, mipmaps: Bool, alpha: Bool = false, isData: Bool = false) async throws -> TextureResource {
        let image = try await Task.detached(priority: .utility) { try Self.makeImage(rgba: rgba, width: width, height: height, alpha: alpha) }.value
        return try await TextureResource(image: image, withName: nil, options: .init(semantic: isData ? .raw : .color, mipmapsMode: mipmaps ? .allocateAndGenerateAll : .none))
    }

    private func makeTexture(rgba: [UInt8], width: Int, height: Int, mipmaps: Bool, alpha: Bool = false, isData: Bool = false) throws -> TextureResource {
        let image = try Self.makeImage(rgba: rgba, width: width, height: height, alpha: alpha)
        let options = TextureResource.CreateOptions(semantic: isData ? .raw : .color, mipmapsMode: mipmaps ? .allocateAndGenerateAll : .none)
        return try TextureResource(image: image, withName: nil, options: options)
    }

    nonisolated private static func makeImage(rgba: [UInt8], width: Int, height: Int, alpha: Bool) throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: (alpha ? CGImageAlphaInfo.last : CGImageAlphaInfo.noneSkipLast).rawValue), provider: provider, decode: nil,
                                  shouldInterpolate: true, intent: .defaultIntent) else { throw TextureFailure() }
        return image
    }

    // MARK: Measurements

    private func publishMetrics() {
        let thermalState = ProcessInfo.processInfo.thermalState
        let thermal = PlaygroundDevice.thermalName(thermalState)
        let thermalRank = PlaygroundDevice.thermalRank(thermal)
        worstThermal = max(worstThermal, thermalRank)
        let memory = PlaygroundDevice.memoryMB()
        peakMemory = max(peakMemory, memory)
        let terrainTotal = terrainTriangles.values.reduce(0, +)
        let waterTotal = chunkTriangles.filter { $0.key < 0 }.values.reduce(0, +)
        let sceneryTotal = chunkTriangles.filter { $0.key >= 0 }.values.reduce(0, +)
        let grassTotal = grassPieces.values.reduce(0) { $0 + $1.triangles }
        let triangles = terrainTotal + sceneryTotal + waterTotal + grassTotal
        trianglesText = "terrain \(terrainTotal / 1000)k, road and plants \(sceneryTotal / 1000)k, water and buildings \(waterTotal / 1000)k, grass \(grassTotal / 1000)k"
        var loading = 0, loaded = 0
        for status in tileStatus.values {
            switch status {
            case .loading: loading += 1
            case .loaded: loaded += 1
            case .failed: break
            }
        }
        model.fps = recorder.currentFPS
        model.averageFPS = recorder.averageFPS
        model.lowFPS = recorder.lowFPS
        model.memoryMB = memory
        model.peakMemoryMB = peakMemory
        model.thermal = thermal
        model.worstThermal = ["nominal", "fair", "serious", "critical"][worstThermal]
        model.triangles = triangles
        model.tilesLoaded = loaded
        model.tilesLoading = loading
        model.waitingSeconds = waiting
        if let route {
            model.osmTotal = OSMWindows.count(route: route)
            model.osmLoaded = osmStatus.values.filter { if case .loaded = $0 { return true } else { return false } }.count
            model.osmDetailTotal = OSMDetails.count(route: route)
            model.prefetchMapTotal = osmPrefetchItems.count
            model.osmDetailLoaded = osmDetailStatus.values.filter { if case .loaded = $0 { return true } else { return false } }.count
        }
        model.distance = distance
        model.elapsed = recorder.seconds
        if let route {
            if osmBlocksMeshing { model.status = "Loading land cover (OpenStreetMap)…" }
            else if waitingNow { model.status = "Waiting for the road ahead: " + waitReason(route: route) }
            else if distance >= route.totalMeters { model.status = "End of the course" }
            else if terrainEntities.isEmpty { model.status = "Loading terrain…" }
            else { model.status = model.isPlaying ? "Riding" : "Paused" }
        }
        let ringsBuilt = Dictionary(grouping: terrainEntities.keys, by: \.zoom).mapValues(\.count)
        Task {
            let stats = await TerrainTileLoader.shared.stats()
            self.model.downloadedMB = Double(stats.bytesDownloaded) / 1_048_576
            self.model.cacheHits = stats.cacheHits
            let osm = await OverpassLoader.shared.stats()
            self.model.osmMB = Double(osm.bytesDownloaded) / 1_048_576
            // The newest problem of the two downloaders; the line goes away when the latest request worked.
            let tileProblem = stats.lastFailure.map { "\($0) (\(stats.failures) failed)" }
            let osmProblem = osm.lastFailure.map { "\($0) (\(osm.failures) failed)" }
            let current = self.model.errorText ?? ""
            if current.isEmpty || current.hasPrefix("OSM ") || current.hasPrefix("Tile ") { self.model.errorText = tileProblem ?? osmProblem }
            self.model.report = self.makeReport(stats: stats, ringsBuilt: ringsBuilt)
        }
    }

    /// Why the road ahead is not there yet, in a few words for the status line and the report.
    private func waitReason(route: LocalRoute) -> String {
        let k = Int(min(distance + 60, route.totalMeters) / Self.chunkLength)
        var parts: [String] = []
        if chunkBuilding.contains(k) { parts.append("chunk \(k) is being built") }
        else if !chunkBuilding.isEmpty { parts.append("chunk \(chunkBuilding.sorted().first ?? 0) is being built, chunk \(k) is next") }
        else if let retry = chunkRetryAfter[k], retry > Date() { parts.append("chunk \(k): terrain heights under the road are missing, trying again") }
        else if sampler == nil { parts.append("no terrain sampler yet") }
        else if chunks[k] != nil { parts.append("fine terrain under the road is not drawn yet, \(meshing.count) tiles being built") }
        else { parts.append("chunk \(k) is not started yet") }
        parts.append("\(pendingApply.count) jobs queued")
        if slowestJobMs > 250 { parts.append("slowest job \(slowestJobLabel) \(Int(slowestJobMs)) ms") }
        return parts.joined(separator: ", ")
    }

    private func makeReport(stats: TerrainTileLoader.Stats, ringsBuilt: [Int: Int]) -> String {
        func f(_ value: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", value) }
        let settings = model.settings
        let env = environment
        let tilesText = ringsBuilt.sorted { $0.key > $1.key }.map { entry in "z\(entry.key): \(entry.value)" }.joined(separator: ", ")
        let lateCauses = recorder.causes.sorted { $0.value.count > $1.value.count }.map { "; after \($0.key) \($0.value.count), longest \(f($0.value.longest, 0))" }.joined()
        let jobText = jobTimes.sorted { $0.value.longest > $1.value.longest }.map { "\($0.key) \($0.value.count), \(f($0.value.sum / Double($0.value.count))), \(f($0.value.longest))" }.joined(separator: "; ")
        let worstSecond = recorder.worstWindowFPS.isFinite ? f(recorder.worstWindowFPS) : "-"
        let seasonText = env?.season.title ?? "-"
        let sunText = f(env?.sunElevation ?? 0, 0)
        return """
        ErgoLab live view spike
        Device: \(PlaygroundDevice.machine), iOS \(UIDevice.current.systemVersion), \(PlaygroundDevice.buildKind)
        Course: \(model.courseTitle), \(f(model.courseMeters / 1000, 1)) km, at \(f(distance / 1000, 2)) km
        Season: \(seasonText) (setting \(settings.season.title)), sun \(sunText) deg, time \(settings.time.title), weather \(settings.weather.title)
        Surface here: \(surfaces.surface(at: distance).title), \(f(surfaces.width(at: distance), 1)) m (not mapped: \(settings.surface.title)), near grid step \(settings.nearStep), plants \(f(settings.plantDensity * 100, 0)) %, sun shadows \(shadowShare > 0 ? "on" : "off")
        Sound here: \(rideText)
        Sky in water: \(hasMirror ? (mirrorProblem ?? (mirror == nil ? "loading" : landMirror?.report ?? "on")) : "off")
        Soft shadows: \(!softShadows ? softProblem ?? "off" : softMap?.problem ?? "drawn \(softMap?.draws ?? 0) times, \(f(softMap?.graphicsTime ?? 0, 2)) ms, \((softMap?.triangles ?? 0) / 1000)k triangles")
        Ground detail: \(settings.groundDetail ? (groundProblem ?? (groundMaterials == nil ? "loading" : "on")) : "off")
        Road: \(settings.roadDetail ? (roadProblem ?? (roadGraphs == nil ? "loading" : "chippings and cracks")) : "plain")
        Clouds: \(settings.cloudDetail ? (cloudProblem ?? (cloudGraph == nil ? "loading" : "drawn")) : "picture")
        Trees: \(settings.treeDetail ? (plantProblem ?? (plantGraphs == nil ? "loading" : "leaves and wind")) : "plain")
        Falling leaves: \(settings.fallingLeaves ? (leafProblem ?? (leafTiles.isEmpty ? "none now" : "\(leafTiles.filter(\.isEnabled).count) of \(leafTiles.count) tiles with \(leafKinds.contains(.leaves) ? "leaves" : "petals")")) : "off")
        On the water: \(settings.waterShine ? (shineProblem ?? (environment?.season == .winter ? "none in winter, \(iceMaterials == nil ? "plain ice" : "snow and cracks on the ice")" : shineMaterial == nil ? "loading" : "glitter and foam")) : "off"); \(lakeLevels.count) lakes with one level for all windows
        Birds: \(settings.birds ? "\(flights.values.map(\.count).reduce(0, +)) near" : "off"); mist in the valleys \(settings.valleyMist ? (mistProblem ?? (mist.isEnabled ? "on" : "none now")) : "off")
        At the lakes: reeds \(settings.reeds ? "\(reeds == nil ? 0 : reedTriangles) triangles" : "off"), boats \(settings.boats ? "\(boats.values.joined().filter(\.entity.isEnabled).count)" : "off"); animals \(settings.movingHerds ? "\(beasts.values.map(\.count).reduce(0, +)) moving" : "stand still")
        Small fliers: bats \(settings.bats ? "\(bats.values.joined().count)" : "off"), seeds \(settings.seeds ? (floaterProblem ?? "\(seedCount)") : "off"), moths \(settings.moths ? (mothsFly ? "at \(detailLamps.values.count { $0.findEntity(named: "moths") != nil }) pieces with lamps" : "none now") : "off")
        Rings on the lakes: \(settings.waterRings ? (ringProblem ?? (ringKind == nil ? "none now" : "\(ringCount) places of \(ringKind == .rain ? "the rain" : "fish")")) : "off")
        In the meadow: \(settings.insects ? (insectProblem ?? (insectKind == nil ? "nothing flies now" : "\(insectCount) \(insectKind == .butterflies ? "butterflies" : "fireflies")")) : "off")
        Shadows of clouds: \(settings.cloudShadows ? (farProblem ?? (cloudShadeAmount == 0 ? "none now" : farGraph == nil ? "loading" : "on")) : "off"); rainbow \(settings.rainbow ? (rainbow.isEnabled ? "on" : "none now") : "off")
        In the air: aircraft \(settings.aircraft ? "\(aircraft.filter(\.isEnabled).count) in sight, \(aircraftLights.count(where: { $0.entity.isEnabled })) with lights" : "off"), balloons \(settings.balloons ? "\(balloons.values.map(\.list.count).reduce(0, +)) near, \(balloons.values.flatMap(\.list).count(where: { $0.flame?.isEnabled == true })) burn" : "off"); light of \(carBeams.count) cars on the road
        At the finish: \(settings.spectators ? "\(crowd.count) people" : "people off"), flags \(settings.finishFlags ? (crowd.flags == nil ? "not yet" : "wave") : "off")
        On the way: wheels of cars \(settings.turningWheels ? "turn" : "stand still"), cyclists \(settings.cyclists ? "\(traffic.cars.count(where: \.isBike))" : "off"), motorcycles \(settings.motorcycles ? "\(traffic.cars.count { $0.kind == .motorcycle })" : "off"), tractors \(settings.tractors ? "\(traffic.cars.count { $0.kind == .tractor })" : "off"), spray \(carSpray.puffs.count(where: \.isAlive)), snow \(drift.streaks.count(where: \.isAlive)), leaves \(whirl.leaves.count(where: \.isAlive)), cars \(settings.cars ? "\(traffic.cars.count(where: { !$0.isBike }))\(carStretch == nil ? " (none on this way)" : "")" : "off"); trains \(settings.trains ? "\(railPaths.count) tracks, \(train == nil ? "none now" : "one under way"), \(gates.count) barriers\(gates.contains { $0.state != .open } ? ", closed" : "")" : "off")
        On the trail: hikers \(settings.hikers ? "\(walkers.groups.map(\.count).reduce(0, +))" : "off"), dogs \(settings.dogs ? "\(dogs.count)" : "off"), herons at the lakes \(settings.herons ? "\(herons.values.count { !$0.isGone })" : "off"); above the trees \(settings.alpineAnimals ? "\(alpine.values.joined().count(where: { $0.animal.kind == .marmot })) marmots, \(alpine.values.joined().count(where: { $0.animal.kind == .chamois })) chamois" : "off"); deer \(settings.deer ? "\(alpine.values.joined().count(where: { $0.animal.kind == .doe || $0.animal.kind == .buck }))" : "off"), swans and ducks \(settings.waterBirds ? "\(waterBirds.values.joined().count)" : "off")
        In the sun: glare \(settings.sunGlare ? (glare.isEnabled ? "step \(glareStep) of 24" : "none now") : "off"); paragliders \(settings.paragliders ? "\(gliders.values.joined().count)" : "off")
        Shooting stars: \(settings.shootingStars ? (meteorsFall ? "now and then" : "none now") : "off"); breath in the cold \(settings.coldBreath ? "\(breath.puffs.count(where: \.isAlive)) puffs" : "off"); glow on the mountains \(settings.alpineGlow ? "on" : "off")
        Snow on the ground: \(!settings.settlingSnow ? "off" : snowSettles ? "step \(snowStep) of \(SettlingSnow.steps)" : "none now")
        Chimneys: \(settings.chimneySmoke ? (smokeProblem ?? (smokeAmount == 0 ? "no smoke now" : smokeMaterial == nil ? "loading" : "smoke in \(detailSmoke.count) pieces")) : "no smoke")
        In the snow: glints \(settings.snowGlints ? (glintProblem ?? (glintsShine ? "\(glintCount), light \(glintStep) of 12" : "none now")) : "off"), icicles \(settings.icicles ? (environment?.season == .winter ? "\(detailExtras.values.map(\.icicles).reduce(0, +))" : "none now") : "off"), trees with snow \(settings.snowSlides ? "\(snowTrees.values.map(\.count).reduce(0, +)), \(slides.count) slides" : "off")
        Water that flies: \(movingProblem.map { $0 + ", " } ?? "")fountains \(settings.fountains ? "\(detailExtras.values.map(\.fountains).reduce(0, +))" : "off"), sprinklers \(settings.sprinklers ? "\(yards.values.map(\.sprinklers).reduce(0, +))" : "off"); in the yards and fields: laundry \(settings.laundry ? "\(yards.values.map(\.lines).reduce(0, +)) lines" : "off"), scarecrows \(settings.scarecrows ? "\(yards.values.map(\.scarecrows).reduce(0, +))" : "off")
        Lights: ring around the sun or moon \(settings.skyHalo ? (halo.isEnabled ? "on" : "none now") : "off"), warning lights \(settings.warningLights ? "\(detailBeacons.values.map(\.children.count).reduce(0, +))" : "off"), lamps in fog \(settings.fogGlow ? (veilProblem ?? (veilMaterial == nil ? "none now" : "glow")) : "off")
        Night: \(settings.nightLights ? "\(stars.model == nil ? "no stars" : "stars"), \(moon.model == nil ? "no moon" : "moon"), lamps \(lampMaterial == nil ? "off" : "on in \(detailLamps.count) pieces"), bike light \(bikeBeam.isEnabled ? "on" : "off")" : "off")
        \(groups.map(\.report).joined(separator: "\n"))
        Dense grass: \(settings.denseGrass ? (grassProblem.map { "stands still, \($0)" } ?? "on") : "off"), \(grassPieces.count) pieces, slowest built in \(f(grassMilliseconds, 0)) ms
        Picture effects: \(model.pictureEffects ? (picture.problem ?? "on, graphics chip \(f(picture.graphicsTime)) ms a frame (it slows down when there is little to do: no measure of the work)") : "off"); hidden things \(settings.occlusionCulling ? "skipped" : "drawn"), lit surfaces \(skyLightProblem ?? (surfacesLit ? "on, light of the sky made in \(f(skyLightMilliseconds, 0)) ms" : "off"))
        Measured load\(model.loadReport.isEmpty ? ": not yet (button Measure)" : ":\n" + model.loadReport)
        Processor for the scene: \(stepText)
        Riding time: \(f(recorder.seconds / 60, 1)) min at \(f(model.speedKmh, 0)) km/h
        FPS: average \(f(recorder.averageFPS)), 1 % low \(f(recorder.lowFPS)), worst second \(worstSecond)
        Late frames: \(recorder.late.short) over 25 ms, \(recorder.late.long) over 50 ms, longest \(f(recorder.late.longest, 0)) ms\(lateCauses)
        Jobs on the main thread (number, mean, longest ms): \(jobText)
        Memory: now \(f(model.memoryMB, 0)) MB, peak \(f(peakMemory, 0)) MB
        Thermal: now \(model.thermal), worst \(model.worstThermal)
        Triangles: \(model.triangles) (\(trianglesText)), terrain tiles built \(tilesText)
        Data: downloaded \(f(Double(stats.bytesDownloaded) / 1_048_576, 1)) MB in \(stats.tilesDownloaded) tiles, \(stats.cacheHits) from cache, \(stats.failures) failed
        Course in the cache: elevation tiles \(model.prefetchTilesDone) of \(model.prefetchTilesTotal), map answers \(model.prefetchMapDone) of \(model.prefetchMapTotal)
        Map (OpenStreetMap): other roads (\(osmFarStatus.values.filter { if case .loaded = $0 { return true } else { return false } }.count) windows read), \(model.osmLoaded) of \(model.osmTotal) windows and \(model.osmDetailLoaded) of \(model.osmDetailTotal) detail pieces loaded, \(f(model.osmMB, 1)) MB downloaded
        Waiting for terrain: \(f(waiting)) s
        Road chunks: \(chunks.count) built, \(chunkBuilding.count) building, \(chunkFailures) failed tries; main-thread jobs: \(jobsRun) run, \(pendingApply.count) queued, slowest \(slowestJobLabel) \(Int(slowestJobMs)) ms
        """
    }
}

extension PlaygroundScene {
    /// What a group of features (`SceneGroup`) knows of the scene and how it draws in it. Places: x east, y up, z south (-north); moving things look along -z.
    @MainActor
    final class Stage {
        private unowned let scene: PlaygroundScene
        fileprivate init(_ scene: PlaygroundScene) { self.scene = scene }

        // MARK: What is there

        var settings: PlaygroundModel.Settings { scene.model.settings }
        /// Season, height of the sun, snow line, sky; `nil` before a course is loaded.
        var environment: LiveEnvironment? { scene.environment }
        var precipitation: PrecipitationKind { scene.precipitationKind }
        var frame: LocalFrame? { scene.frame }
        var route: LocalRoute? { scene.route }
        /// How far the rider is along the course (m), how fast it goes (km/h), and whether it moves.
        var distance: Double { scene.distance }
        var speedKmh: Double { scene.model.speedKmh }
        var isRiding: Bool { scene.model.isPlaying && !scene.waitingNow }
        var rider: SIMD3<Float> { scene.rider.position }
        var forward: SIMD3<Float> { scene.rider.orientation.act(SIMD3(0, 0, -1)) }
        var eye: SIMD3<Float> { scene.camera.position(relativeTo: nil) }
        /// 0 in the open, 1 in a tunnel.
        var tunnelDark: Double { scene.tunnelDark }
        /// Surface, width, ditches and lifts of the ride's way.
        var surfaces: RouteSurfaces { scene.surfaces }
        /// The ground without what is dug and lifted at the way; safe to take along to another thread (as `route`, `surfaces` and `landCover` are).
        var sampler: TerrainSampler? { scene.sampler }
        var landCover: LandCoverMap? { scene.landCover }
        /// The map of a piece of the way (`OSMDetails.length`): houses, streets, trees ...; `nil` until it is there.
        func details(_ piece: Int) -> OSMData? { scene.osmDetailData[piece] }
        /// The homes of a piece as they are drawn now (another object when they were built again); `nil` as long as they are not in the scene.
        func homes(_ piece: Int) -> BuildingMesh.Homes? { scene.detailExtras[piece]?.homes }
        /// Whether the land cover between two distances is there.
        func hasLand(from start: Double, to end: Double) -> Bool {
            guard let route else { return false }
            return OSMWindows.indices(route: route, from: max(start, 0), to: min(end, route.totalMeters)).allSatisfy { k in
                if case .loaded? = scene.osmStatus[k] { return true } else { return false }
            }
        }
        /// Rivers and brooks beside the way between two distances (the narrow ones are not in the land cover); they are there as soon as the land is.
        func waterways(from start: Double, to end: Double) -> [OSMWaterway] {
            guard let route else { return [] }
            return OSMWindows.indices(route: route, from: max(start, 0), to: min(end, route.totalMeters)).flatMap { scene.osmWater[$0]?.waterways ?? [] }
        }
        /// The lakes of the windows of the map that are built. A window is built again and again during a ride, the same lake comes with more than one window:
        /// keep what you place by a cell of the world, not by the lake.
        var lakes: [LakeBoats.Lake] { scene.ringLakes.keys.sorted().flatMap { scene.ringLakes[$0] ?? [] } }
        /// Swans, ducks and herons of these lakes (also when they are switched off), and the lines of the rivers and streams.
        var lakeBirds: [WaterBirds.Group] { scene.lakeBirds.keys.sorted().flatMap { scene.lakeBirds[$0] ?? [] } }
        var lakeHerons: [Herons.Heron] { scene.lakeHerons.keys.sorted().flatMap { scene.lakeHerons[$0] ?? [] } }
        var rivers: [[SIMD2<Double>]] { scene.osmWater.keys.sorted().flatMap { scene.osmWater[$0]?.waterways.map(\.points) ?? [] } }
        /// Goes up with every tile of heights that arrives.
        var tilesArrived: Int { scene.tilesArrived }
        /// Whether the way at a distance is built (road and plants).
        func isBuilt(at distance: Double) -> Bool { scene.chunks[max(Int(distance / PlaygroundScene.chunkLength), 0)] != nil }
        /// Light of unlit things now (linear, 0 ... 1), and how bright lamps are (0 by day ... 1 by night).
        var light: Float { environment.map { Float(SunLight.linear(SunLight.unlitFactor(elevation: $0.sunElevation))) } ?? 1 }
        var lamps: Double { environment.map { Double(NightSky.lamps(sunElevation: $0.sunElevation)) } ?? 0 }

        /// What was true when work on another thread began: compare it afterwards and drop the result if it differs.
        struct Moment: Equatable { fileprivate var generation: Int, course: Int }
        var now: Moment { Moment(generation: scene.generation, course: scene.courseSerial) }

        /// The vehicles that come towards the rider, and how they stand in the scene now.
        var oncoming: [(car: RoadTraffic.Car, position: SIMD3<Float>, orientation: simd_quatf)] { scene.traffic.cars.compactMap { car in scene.carEntities[car.number].map { (car, $0.position, $0.orientation) } } }
        /// Whether the light of the bike is on.
        var hasBikeLight: Bool { scene.tailLight.isEnabled }
        /// Bridges and tunnels of the way near the rider.
        var roadLevels: RoadLevels { scene.roadLevels }

        /// What the wheels or shoes throw up now (`GroundPuffKind.on`), the turns of the pedals or strides so far, and how far behind the rider the camera is (m; 0 = at the eyes).
        var thrown: GroundPuffKind? { scene.thrownKind }
        var phase: Double { scene.crankPhase }
        var sport: LiveSport { scene.model.sport }
        var cameraBehind: Double { scene.model.cameraMode.behindDistance(for: scene.model.sport) }
        /// Whether there is open water at a place on the way: a ford at a distance along it, or a puddle.
        func isWater(at place: SIMD3<Float>, along: Double) -> Bool {
            guard environment?.season != .winter else { return false }
            if scene.waterFords.values.contains(where: { $0.contains { $0.contains(along) } }) { return true }
            let k = max(Int(along / PlaygroundScene.chunkLength), 0)
            return (k - 1...k + 1).contains { scene.chunks[$0] != nil && scene.puddlePlaces[$0]?.contains { $0.contains(place) } == true }
        }

        // MARK: Heights

        /// The ground as it is drawn near the way (with its ditch); `nil` where the fine heights are not there yet.
        func drawnGround(east: Double, north: Double) -> Double? {
            guard let route, let height = sampler?.nearHeight(east: east, north: north) else { return nil }
            return height - surfaces.trench(route: route, east: east, north: north)
        }
        /// The top of the road (also on bridges and in tunnels) at a place on it and its distance along the course.
        func road(east: Double, north: Double, at distance: Double) -> Double {
            let kept = scene.lastGround
            defer { scene.lastGround = kept }
            return scene.roadHeight(east: east, north: north, at: distance) + surfaces.lift(at: distance)
        }

        // MARK: Drawing

        /// Meshes for things that move or are few (`body`), made on another thread. Nothing comes back when the scene was built again meanwhile.
        func meshes(_ name: String, _ make: @escaping @Sendable () -> [MeshData]) async -> [MeshResource]? {
            let started = now
            var made: [MeshResource] = []
            for mesh in await Task.detached(priority: .utility, operation: make).value {
                guard let resource = try? await MeshResource(from: [scene.figureDescriptor(mesh, name: name)]) else { return nil }
                made.append(resource)
            }
            return started == now ? made : nil
        }
        /// A thing that moves, in the colours of `ObjectPalette`, softly shaded, in the light of the hour and in the fog; it is in the scene at once.
        func body(_ mesh: MeshResource) -> ModelEntity? { scene.vehicle(mesh) }
        /// Many things that stand, in one mesh with places of the world; shaded and fogged as houses and map objects are.
        func standing(_ mesh: MeshData, name: String) async -> ModelEntity? {
            let started = now
            guard !mesh.isEmpty, let resource = try? await MeshResource(from: [scene.descriptor(mesh, name: name, shaded: true, receives: true)]), started == now, let material = scene.objectMaterial else { return nil }
            let entity = ModelEntity(mesh: resource, materials: [material])
            scene.sceneryRoot.addChild(entity)
            scene.registerHaze(entity, kind: .palette)
            scene.castSoftly(entity, mesh)
            return entity
        }
        /// A mesh as it is (its own `uv` and normals), for materials of your own.
        func plain(_ mesh: MeshData, name: String) async -> MeshResource? { try? await MeshResource(from: [scene.descriptor(mesh, name: name)]) }
        /// Adds an entity with a material of its own. It casts no shadow.
        func add(_ entity: Entity) {
            entity.components.set(DynamicLightShadowComponent(castsShadow: false))
            scene.sceneryRoot.addChild(entity)
        }
        /// Takes an entity with all its children out of the scene.
        func remove(_ entity: Entity) {
            func forget(_ one: Entity) {
                scene.hazeTargets[ObjectIdentifier(one)] = nil
                for child in one.children { forget(child) }
            }
            forget(entity)
            entity.removeFromParent()
        }
        /// 0: invisible ... 1: solid.
        func setClear(_ entity: ModelEntity, _ clear: Float) { scene.setClear(entity, clear) }
        /// How much of a thing the fog hides at a distance (for materials that the scene does not fog).
        func haze(_ distance: Double) -> Double { Double(environment?.sky.objectHaze(distance: distance) ?? 0) }

        func texture(rgba: [UInt8], width: Int, height: Int, mipmaps: Bool = true, alpha: Bool = false) -> TextureResource? {
            try? scene.makeTexture(rgba: rgba, width: width, height: height, mipmaps: mipmaps, alpha: alpha)
        }
        /// An unlit, transparent material seen from both sides that writes no depth.
        func seeThrough(_ texture: TextureResource) -> UnlitMaterial { scene.seeThrough(texture) }
        /// The order of things in the sky: behind the clouds.
        var skyOrder: ModelSortGroup { scene.skyOrder }
    }
}

typealias SceneStage = PlaygroundScene.Stage
