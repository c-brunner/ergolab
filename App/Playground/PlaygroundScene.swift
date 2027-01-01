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
    struct Ring {
        let zoom: Int
        /// Terrain tiles around the rider's tile (a 3 x 3 block).
        let radius: Int
        let textureStride: Int
        /// Deep enough to close the step to the next level (up to 65 m between zoom 14 and 12 and 150 m between 12 and 10 were measured).
        let skirt: Float
        let haze: Float
    }

    static let rings: [Int: Ring] = [
        14: Ring(zoom: 14, radius: 1, textureStride: 1, skirt: 100, haze: 0.0),
        12: Ring(zoom: 12, radius: 1, textureStride: 1, skirt: 250, haze: 0.3),
        10: Ring(zoom: 10, radius: 1, textureStride: 2, skirt: 250, haze: 0.62)
    ]
    private static let maxNearTiles = 14
    static let chunkLength = 250.0
    static let lookBehind = 300.0
    static let lookAhead = 1500.0

    enum TerrainTileMesh: Sendable { case fine(MeshData), coarse(CoarseMesh) }

    enum TileStatus { case loading, loaded, failed(Date) }

    let model: PlaygroundModel
    /// Groups of features with files of their own.
    lazy var groups: [any SceneGroup] = { let stage = SceneStage(self); return [SkyGroup(stage: stage), AnimalGroup(stage: stage), VillageGroup(stage: stage), RoadGroup(stage: stage), LandGroup(stage: stage), ParticleGroup(stage: stage)] }()
    /// What the groups draw now, for pictures while testing.
    var sights: [SceneSight] { groups.flatMap(\.sights) }

    // Scene graph
    let root = Entity()
    let terrainRoot = Entity()
    let sceneryRoot = Entity()
    let camera = PerspectiveCamera()
    let sun = DirectionalLight()
    let sky = ModelEntity()
    /// The clouds: a second, slightly smaller dome with a transparent cloud texture that turns slowly (the wind).
    let cloudSky = ModelEntity()
    /// Stars and moon between the two domes.
    let stars = ModelEntity(), moon = ModelEntity()
    /// The light of the street lamps of each detail piece, and its material (`nil` by day).
    var detailLamps: [Int: ModelEntity] = [:]
    /// The ring around the sun or the moon, the red lamps on masts by piece, the balls of light around lamps in fog.
    let halo = ModelEntity()
    var detailBeacons: [Int: Entity] = [:], beaconLook: (mesh: MeshResource, material: UnlitMaterial)?, beaconClock = 0.0, veilMaterial: ShaderGraphMaterial?, veilShare: Float = 0, veilGraph: ShaderGraphMaterial?, veilLoading = false, veilProblem: String?
    /// Shadows of the clouds: their picture (black: none), how strong they are, and the material of the far terrain that shows them.
    var cloudShadows: TextureResource?, cloudShadeAmount: Float = 0
    var farGraph: ShaderGraphMaterial?, farLoading = false, farProblem: String?
    /// Rainbow, aircraft with trails, balloons by piece of the way. The trails are drawn before the clouds, which cover them.
    let rainbow = ModelEntity(), skyOrder = ModelSortGroup(depthPass: nil)
    var aircraftLights: [(entity: Entity, flash: ModelEntity)] = []
    var aircraft: [ModelEntity] = [], flightClock = 260.0
    /// Oncoming cars (`RoadTraffic`): the simulation, what is drawn, and what is looked up now and then: the usable stretch, roundabouts by detail piece.
    var traffic = RoadTraffic(), carEntities: [Int: ModelEntity] = [:], carMeshes: [Int: MeshResource] = [:]
    /// The cyclists among them: frames of the legs by look, the wheels of each, the spray behind the nearest car.
    var carBeams: [Int: (entity: ModelEntity, start: Double, tiles: Int)] = [:], carBeamMaterial: UnlitMaterial?
    var motorcycleMeshes: [MeshResource] = [], tractorMeshes: [MeshResource] = [], trailers: [Int: ModelEntity] = [:]
    /// Snow plough, timber lorry, coach (`HeavyVehicles`), and where the ride is on a main road, by detail piece.
    var heavyMeshes: [MeshResource] = [], mainRoads: [Int: Set<Int>] = [:]
    /// The turning wheels of motorcycles, tractors and their trailers with their radius, and a mesh for each form.
    var vehicleWheels: [Int: [(entity: ModelEntity, radius: Float)]] = [:], vehicleWheelMeshes: [RoadVehicles.Wheel: MeshResource] = [:]
    var bikeMeshes: [Int: [MeshResource]] = [:], bikesBuilding = false, bikeWheels: [Int: [ModelEntity]] = [:], carSpray = GroundPuffs(), spraySide: Float = 1
    /// Snow that drifts over the road, and leaves behind the wheel.
    var drift = SnowDrift(), driftEntities: [ModelEntity] = [], driftMaterials: [UnlitMaterial] = [], driftOpen = false, driftCheck = 0.0
    var whirl = LeafWhirl(), whirlEntities: [ModelEntity] = [], whirlMaterials: [UnlitMaterial] = [], whirlTrees = 0, whirlCheck = 0.0
    var carStretch: ClosedRange<Double>?, carOpen = 0.0, carCheck = 0.0, roundabouts: [Int: [ClosedRange<Double>]] = [:]
    /// Hikers on the trails (`TrailWalkers`): the simulation, the entities and the side that each group steps to, the frames of the stride by look (the last one stands).
    var walkers = TrailWalkers(), hikerEntities: [Int: [ModelEntity]] = [:], hikerSides: [Int: Double] = [:], dogs: [Int: ModelEntity] = [:], dogMeshes: [MeshResource] = [], hikerMeshes: [Int: [MeshResource]] = [:], hikersBuilding = false
    /// Marmots and chamois (`AlpineAnimals`) by piece of the way. `rise`: 0 on all fours ... 1 upright.
    struct AlpineOne { var body: ModelEntity, head: ModelEntity?, animal: AlpineAnimals.Animal, rise: Float = 0, isUp = false }
    var alpine: [Int: [AlpineOne]] = [:], alpineMeshes: [MeshResource] = [], alpineClock = 0.0, alpineCheck = 0.0
    /// Swans and ducks: the groups by window of the map, and those that swim.
    var animalMeshesBuilding = Set<String>()
    /// People and flags at the finish: groups with some positions of the arms, one entity with all flags.
    struct Crowd {
        var isPlaced = false, isBuilding = false, clock = 0.0, next = 0.0, count = 0
        var origin = SIMD3<Float>.zero, people: [[MeshResource]] = [], groups: [ModelEntity] = [], shapes: [MeshResource] = [], flags: ModelEntity?
    }
    var crowd = Crowd()
    /// Snow and cracks on frozen lakes: the pictures (made once), their materials for the light of now, and the layers of each window of the map.
    var icePixels: ([UInt8], [UInt8])?, iceMaterials: [UnlitMaterial]?, iceBuilding = false, windowIce: [Int: [MeshData]] = [:]
    /// Herons by window of the map; those that are shown, with the clock at which they flew off (`gone`: until the rider is far away).
    struct HeronOne { var heron: Herons.Heron, body: ModelEntity, wings: [ModelEntity], start: Double? = nil, isGone = false, born: Double }
    var lakeHerons: [Int: [Herons.Heron]] = [:], herons: [SIMD2<Int>: HeronOne] = [:], heronMeshes: [MeshResource] = [], heronCheck = 0.0
    var lakeBirds: [Int: [WaterBirds.Group]] = [:], lakeLevels: [LakeKey: Double] = [:], windowLakes: [Int: [LakeKey: Double]] = [:], waterBirds: [SIMD2<Int>: [(entity: ModelEntity, bird: WaterBirds.Bird)]] = [:], waterBirdMeshes: [MeshResource] = [], waterBirdCheck = 0.0
    /// The tracks around the rider (`RailTraffic`), the detail pieces they were made of, and the train that is under way.
    var railPaths: [RailTraffic.Path] = [], railPieces: Set<Int> = [], railBuilding = false, railCrossings: [LevelCrossingMesh.Crossing] = []
    var train: RailTraffic.Train?, trainTime = 0.0, trainWait = 6.0, trainCheck = 0.0, trainCount = 0
    var trainEntities: [ModelEntity] = [], trainMeshes: (first: MeshResource, other: MeshResource)?
    struct Gate { var crossing: LevelCrossingMesh.Crossing, parts: [ModelEntity], arms: [(entity: ModelEntity, arm: CrossingGate.Arm)], lamps: [ModelEntity], state = CrossingGate.State.open }
    var gates: [Gate] = [], headlightMaterial: UnlitMaterial?
    /// A shooting star, the time of the night sky, and the number of its slot with the direction of the ride at its beginning.
    let meteor = ModelEntity()
    var meteorClock = 30.0, meteorSlot = Int.min, meteorAhead = 0.0, meteorsFall = false
    /// Processor time of `step` (ms a frame): the mean of the last half second, the mean since the last change of settings, the longest frame of the half second.
    var stepTime = (sum: 0.0, frames: 0, longest: 0.0), stepText = "-"
    var balloons: [Int: (since: Double, list: [(entity: ModelEntity, flame: ModelEntity?, balloon: HotAirBalloons.Balloon)])] = [:]
    var flame: (mesh: MeshResource, material: UnlitMaterial)?
    var balloonMeshes: [MeshResource] = [], balloonClock = 0.0, balloonCheck = 0.0
    /// Boats by window of the map, and the animals of the chunks near the rider (`HerdLife`) with the parts that move.
    /// Paragliders by piece of the way, and the shine of the sun in front of the eye.
    var gliders: [Int: [(entity: ModelEntity, glider: Paragliders.Glider)]] = [:], gliderMeshes: [MeshResource] = [], gliderCheck = 0.0
    let glare = ModelEntity()
    var glareProgram: UnlitMaterial.Program?, glareTexture: TextureResource?, glareCheck = 0.0, glareWanted: Float = 0, glareOpen: Float = 0, glareStep = -1
    var boats: [Int: [(entity: ModelEntity, oars: [ModelEntity], wake: ModelEntity?, boat: LakeBoats.Boat)]] = [:], wakeMaterial: UnlitMaterial?
    /// The wakes of the boats of a window, by their places (`LakeBoats.Boat.cell`), made with its water.
    var wakeMeshes: [Int: [SIMD2<Int>: MeshResource]] = [:], boatMeshes: [String: MeshResource] = [:]
    /// Places for reeds by window, the reeds around the rider and where they were made.
    var reedBanks: [Int: [ReedBelt.Bank]] = [:], reeds: ModelEntity?, reedPlace: SIMD2<Double>?, reedsBuilding = false, reedTriangles = 0
    var lakeBoats: [Int: [LakeBoats.Boat]] = [:], boatCheck = 0.0
    struct Beast { var body: ModelEntity, head: ModelEntity, legs: [ModelEntity], animal: FieldLife.Animal, ground: Double, band: Int }
    var herds: [Int: [FieldLife.Animal]] = [:], beasts: [Int: [Beast]] = [:], herdMeshes: [(body: MeshResource, head: MeshResource, leg: MeshResource)] = []
    var herdClock = 0.0, herdCheck = 0.0
    /// Butterflies or fireflies near the rider, and where their mesh was made.
    let insects = ModelEntity()
    var insectGraphs: [Bool: ShaderGraphMaterial] = [:], insectKind: MeadowInsects.Kind?, insectPlace: Double?, insectTiles = 0, insectCount = 0
    /// Bats by piece of the way; seeds over the meadows; the material of the moths around the lamps (their meshes belong to the light of the lamps).
    var bats: [Int: [(entity: ModelEntity, bat: Bats.Bat)]] = [:], batMeshes: [MeshResource] = [], batCheck = 0.0
    let seeds = ModelEntity()
    /// Crystals that glint on the snow, and the snow that slides off conifers (the trees by road chunk).
    let glints = ModelEntity()
    var glintGraph: ShaderGraphMaterial?, glintProblem: String?, glintLoading = false, glintsShine = false, glintPlace: Double?, glintTiles = 0, glintCount = 0, glintsBuilding = false, glintOpen: Float = 0, glintWanted: Float = 0, glintStep = -1, glintCheck = 0.0
    var slides = SnowSlides(), slideSnow = GroundPuffs(), snowTrees: [Int: [SnowSlides.Tree]] = [:]
    /// What else belongs to a detail piece.
    struct DetailExtras: Sendable { var icicles = 0, fountains = 0, moving: [(kind: MovingKind, mesh: MeshData)] = [], homes: BuildingMesh.Homes? }
    /// Things of a detail piece that their material moves: each kind has one, loaded when it is first needed.
    enum MovingKind: String, CaseIterable, Sendable {
        case fountain, sprinkler, laundry
        var graph: (path: String, text: String) { switch self {
        case .fountain: (WaterJetGraph.materialPath, WaterJetGraph.usda(.fountain))
        case .sprinkler: (WaterJetGraph.materialPath, WaterJetGraph.usda(.sprinkler))
        case .laundry: (LaundryGraph.materialPath, LaundryGraph.usda())
        } }
        var margin: Float { self == .laundry ? 0.5 : WaterJets.margin(self == .fountain ? .fountain : .sprinkler) }
    }
    var movingGraphs: [MovingKind: ShaderGraphMaterial] = [:], movingLoading: Set<MovingKind> = [], movingProblem: String?, detailMoving: [Int: [(kind: MovingKind, entity: ModelEntity)]] = [:]
    /// Sprinklers, laundry and scarecrows by detail piece (`YardLife`): they need the land and the houses.
    struct Yard { var stands: ModelEntity?, moving: [(kind: MovingKind, entity: ModelEntity)] = [], sprinklers = 0, lines = 0, scarecrows = 0, tiles = 0, isOpen = false, clear: Float = 0 }
    var yards: [Int: Yard] = [:], yardBuilding = false, yardCheck = 0.0
    var detailExtras: [Int: DetailExtras] = [:]
    var floaterGraphs: [Floaters.Kind: ShaderGraphMaterial] = [:], floatersLoading: Set<Floaters.Kind> = [], floaterProblem: String?, seedsFly = false, seedPlace: Double?, seedTiles = 0, seedCount = 0, seedsBuilding = false, mothsFly = false
    /// Rings of the rain and of fish on the lakes.
    let rings = ModelEntity()
    var ringGraphs: [WaterRings.Kind: ShaderGraphMaterial] = [:], ringKind: WaterRings.Kind?, ringPlace: SIMD3<Float>?, ringCount = 0, ringLakes: [Int: [LakeBoats.Lake]] = [:]
    var ringsLoading = false, ringProblem: String?, ringsBuilding = false
    var insectsLoading = false, insectProblem: String?, insectsBuilding = false
    /// The birds by piece of the way, and their mesh.
    var flights: [Int: [(entity: ModelEntity, bird: BirdFlight.Bird)]] = [:]
    var birdMesh: MeshResource?
    var birdClock = 0.0, birdCheck = 0.0
    /// The mist in the valleys, and where it was made for.
    let mist = ModelEntity()
    var mistGraph: ShaderGraphMaterial?
    var mistMaterial: ShaderGraphMaterial?
    var mistProblem: String?
    var mistLoading = false, mistBuilding = false
    var mistPlace: SIMD2<Double>?, mistTiles = 0
    /// How long it has been snowing (s), and how white everything is by now (`SettlingSnow.step`).
    var snowClock = 0.0, snowStep = 0
    var plainMask: TextureResource?
    /// Smoke of the chimneys by detail piece, and its material.
    var detailSmoke: [Int: ModelEntity] = [:]
    var smokeGraph: ShaderGraphMaterial?
    var smokeMaterial: ShaderGraphMaterial?
    var smokeProblem: String?
    var smokeLoading = false
    /// The beam of the bike, where its surface starts (m along the route), and the red light.
    let bikeBeam = ModelEntity(), tailLight = ModelEntity()
    var beamMaterial: UnlitMaterial?
    var beamStart: Double?, beamTiles = 0
    var lampMaterial: UnlitMaterial?
    /// The leaves that fall in autumn: tiles like those of the rain, and the trees they fall from, by road chunk.
    let leavesRoot = Entity()
    var leafTiles: [ModelEntity] = []
    var leafTrees: [Int: [FallingLeaves.Tree]] = [:]
    /// The materials (`true`: of the petals), the meshes, and what each tile shows now.
    var leafGraphs: [Bool: ShaderGraphMaterial] = [:], leafMeshes: [FallingLeaves.Kind: MeshResource] = [:], leafKinds: [FallingLeaves.Kind?] = []
    /// The material of the glitter and the foam on the water, and what it looks like now.
    var shineGraph: ShaderGraphMaterial?
    var shineMaterial: ShaderGraphMaterial?
    var shineProblem: String?
    var shineLoading = false
    var leafProblem: String?
    var leafLoading = false
    var leafClock = 0.0, leafCheck = 0.0
    var cloudAngle = 0.0
    var cloudNormalMaterial: (any Material)?
    var cloudFlashMaterial: (any Material)?
    /// The material that draws the clouds for every pixel, its pattern, and the turn of the dome that its sun belongs to. What went wrong is in the
    /// report; the clouds are then a picture.
    var cloudGraph: ShaderGraphMaterial?
    var cloudPattern: TextureResource?
    var cloudLoading = false
    var cloudProblem: String?
    var cloudSunAngle = 0.0
    let rider = ModelEntity()
    let frontWheel = ModelEntity()
    let rearWheel = ModelEntity()
    /// Handlebar and hands (cycling) or swinging arms (running) in the first-person view; hangs on the camera.
    let cockpit = ModelEntity()
    // Rain and snow: 12 copies of one tile of streaks or flakes on a world grid around the rider.
    let precipitationRoot = Entity()
    var precipitationTiles: [ModelEntity] = []
    var precipitationKind: PrecipitationKind = .none
    var precipitationClock = 0.0
    // Thunderstorm: flashes (sky, sun light, screen veil) and thunder after the flash.
    var stormOn = false
    var stormClock = 0.0
    var nextStrike = 0
    var pendingThunder: [(time: Double, distance: Double)] = []
    var skyNormalMaterial: UnlitMaterial?
    var skyFlashMaterial: UnlitMaterial?
    var skyFlashing = false
    var sunBaseIntensity: Float = 0
    var lastFlash: Float = 0
    let sound = LiveSound()
    /// The live view is on the screen (frames can still come in after it was left).
    var isShown = true
    // Dust, spray or snow behind the rider: a fixed set of soft discs that face the camera.
    var puffs = GroundPuffs()
    /// The confetti at the finish: when it was fired, and an entity for each piece while it is there.
    var confetti: (pieces: FinishConfetti, time: Double)?
    var confettiEntities: [ModelEntity] = []
    var puffEntities: [ModelEntity] = []
    /// The materials of the puffs from hardly visible to full, for each kind (`puffMaterial`).
    /// The breath of the rider in the cold (`ColdBreath`).
    var breath = GroundPuffs(), breathPhase = 0.0, breathWait = 0.0
    /// Of each kind one for every step of the opacity, made when it is needed: all 16 at once took up to 9 ms.
    var puffMaterials: [GroundPuffKind: (base: UnlitMaterial, steps: [Int: UnlitMaterial])] = [:]
    var puffTexture: TextureResource?
    var rideText = "-"
    // The bolt in the sky while a strike flashes.
    let bolt = ModelEntity()
    var boltStrike = -1
    var cockpitMeshes: [MeshResource] = []
    var cockpitRunningMeshes: [MeshResource] = []
    var cockpitFrame = -1
    var subscription: EventSubscription?

    // Route and terrain
    var frame: LocalFrame?
    var route: LocalRoute?
    var sampler: TerrainSampler?
    /// Where the road leaves the ground (bridges, tunnels) near the rider, found again when the map or the terrain changes or the rider has moved on.
    var roadLevels = RoadLevels()
    var roadLevelsKey: (bridges: Int, tunnels: Int, tiles: Int, centre: Double)?
    /// 0 in the open, 1 in a tunnel: the sun light is dimmed with it.
    var tunnelDark = 0.0
    /// The look of the colours now, on its way to that of the hour and the weather.
    var gradingLook: GradingLook?
    /// Valley and mountains around, for the light in the air (`SunRays`).
    var airAround = SunRays.Surroundings()
    var environment: LiveEnvironment?
    var generation = 0
    var tileStatus: [TileID: TileStatus] = [:]
    var wantedMeshed: Set<TileID> = []
    var meshing: Set<TileID> = []
    var terrainEntities: [TileID: ModelEntity] = [:]
    var terrainTriangles: [TileID: Int] = [:]
    /// The surfaces of the drawn coarse tiles and the finer tiles they were cut for (`CoarseTerrain`).
    var coarseTiles: [TileID: (mesh: CoarseMesh, cover: CoarseTerrain.Cover)] = [:]
    var coarseMaterials: [TileID: UnlitMaterial] = [:]
    /// Fine tiles whose land cover has changed: they stay drawn until the new one is ready (the coarse ground could cover the road).
    var staleTerrain: Set<TileID> = []
    /// The tunnels that the drawn fine tiles were cut with (`TunnelCut`).
    var terrainTunnels: [TileID: [TunnelCut.Key]] = [:]
    var chunks: [Int: [ModelEntity]] = [:]
    var chunkTriangles: [Int: Int] = [:]
    /// The earliest chunk whose road a chunk uses where the course comes by a second time (`SceneryChunkData.usesRoadAt`).
    var chunkUsesRoad: [Int: Int] = [:]
    /// The two plant meshes of a route chunk; one of them is shown (`SceneryDetail`). The second one is uploaded a moment after the first.
    struct ChunkPlants {
        var near: ModelEntity?
        var distant: ModelEntity?
        var showsNear: Bool
        let nearTriangles: Int
        let distantTriangles: Int
        /// Road and rails.
        let otherTriangles: Int
    }
    var chunkPlants: [Int: ChunkPlants] = [:]
    var chunkBuilding: Set<Int> = []
    var chunkBuildStarted: Date?
    var chunkFailures = 0
    private var pendingLabels: [String] = []
    var slowestJobMs = 0.0
    var slowestJobLabel = ""
    /// What the main thread has done since the last frame and in the one before, and the jobs of each kind (`enqueue`) so far.
    var workDone: [(kind: String, milliseconds: Double)] = [], workBefore: [(kind: String, milliseconds: Double)] = [], jobTimes: [String: (count: Int, sum: Double, longest: Double)] = [:]
    var jobsRun = 0
    var chunkRetryAfter: [Int: Date] = [:]

    // Materials
    /// How a stretch of the ride's way is drawn.
    struct RoadLook: Hashable {
        var surface: RoadSurface
        var snowy: Bool
        /// The other streets of the map: all their looks are in one texture (`StreetTexture`).
        var isStreets = false
        static let streets = RoadLook(surface: .asphalt, snowy: false, isStreets: true)
    }
    /// The materials of the ride's way for each fog band (0 = none), made when they are needed: the textures are baked on the CPU.
    struct RoadKey: Hashable { var look: RoadLook; var band: Int }
    var roadMaterials: [RoadKey: any Material] = [:] { didSet { if roadMaterials.isEmpty { lookSerial += 1 } } }
    /// The part of the brightness of sunny ground that comes from the sun (what a shadow takes away); 0 = shadows are off and nothing is lit.
    var shadowShare: Float = 0
    /// How free the sun is for the contact shadows: now, wanted, and the time to the next look.
    var contactSun: (open: Float, wanted: Float, check: Double) = (0, 0, 0)
    /// The light that shows an untextured white surface facing it just as an unlit material does (measured, see `Plans/live-view-architecture.md`).
    static let shadowSunLux: Float = 3140
    static let shadowReach: Float = 120
    /// Soft shadows of what stands still (`ShadowRules`, `.softshadows`); the shadow maps of RealityKit are then for the rider and small things only.
    var softMap: SoftShadowMap?
    var softShadows = false
    var sunlitGraph: ShaderGraphMaterial?, sunlitLoading = false, sunlitMissed = false, softProblem: String?
    static let sunDiscBrightness: Float = 6
    /// The disc of the sun, brighter than the sky texture can be (white in a texture ends up light grey on the screen).
    let sunDisc = ModelEntity()
    /// No light from an environment for the surfaces that the shadow sun lights (their shade is in the material).
    let noEnvironment: Entity = {
        let entity = Entity()
        entity.components.set(ImageBasedLightComponent(source: .none))
        return entity
    }()
    /// The light of the sky for lit surfaces (`litSurfaces`), and whether they are lit at the moment.
    let skyLight = Entity()
    var surfacesLit: Bool { (model.settings.litSurfaces || model.settings.render.contains(.skylight)) && shadowShare > 0 && skyLightProblem == nil }
    /// The picture of the surroundings that is shown, the one that comes in its place (over some seconds, when the ground gets another colour), what they were made for,
    /// and how long that took (ms; the main thread goes on meanwhile).
    var skyLightMap: EnvironmentResource?
    var skyLightNext: (map: EnvironmentResource, clock: Double)?
    var skyLightMade: (generation: Int, ground: SIMD3<Float>)?
    var skyLightBuilding = false
    var skyLightProblem: String?
    var skyLightMilliseconds = 0.0
    /// Noise, relief, roughness and snow on the ground and the road: what the loaded graphs have.
    var finish: SurfaceFinish = []
    /// One pixel for all materials that shine: whether the sun and the sky come to the rider (`SurfaceRoughness.openPixel`), and what it holds now.
    var openPicture: TextureResource?, openCheck = 0.0, openWanted: Float = 1, openSun: Float = 1, openSteps = SIMD2(-1, -1)
    var objectMaterial: (any Material)?
    /// The cyclist and the runner: bright, saturated colours carried by a glow of their own (the sun light is dimmed so that the sum does not wash out), never fogged or toned by the season.
    /// Unlit: the colours of the figure are shown as they are (lit, they were washed out by sun and tone mapping).
    var figureMaterial: (any Material)?
    var figureMaterials: [any Material]? {
        if let figureMaterial { return [figureMaterial] }
        if let objectMaterial { return [objectMaterial] }
        return nil
    }
    // Fog on scenery: one colour table (and road texture) per distance band, see SkyConditions.hazeBandEdges.
    enum HazeKind { case road(RoadLook), palette, wall(Int), water, stream, plants }
    struct HazeTarget { let entity: ModelEntity; let kind: HazeKind; var band: Int = -1 }
    var hazeTargets: [ObjectIdentifier: HazeTarget] = [:]
    var hazeObjectMaterials: [UnlitMaterial] = []
    /// The material of the plants with leaves and wind (unlit, lit), its two fixed textures, loaded once, and the finished ones by fog band (-1: no fog).
    /// What went wrong is in the report; the plants then have the material of all other things.
    var plantGraphs: (unlit: ShaderGraphMaterial, lit: ShaderGraphMaterial)?
    var plantTextures: (kinds: TextureResource, pattern: TextureResource)?
    var plantLoadingSince: Date?
    var plantProblem: String?
    /// The material of roads with chippings and rings of the rain (unlit, lit), and its pattern, loaded once.
    var raggedRoad: ShaderGraphMaterial?
    var roadGraphs: (unlit: ShaderGraphMaterial, lit: ShaderGraphMaterial)?
    var roadPattern: TextureResource?
    /// The pictures of the fine relief of the ground and the road (`SurfaceRelief`), and the relief of the walls (`WallRelief`); each is made once.
    struct ReliefTextures { var fine: TextureResource, wide: TextureResource }
    var groundRelief: ReliefTextures?, roadRelief: ReliefTextures?
    var wallRelief: WallRelief.Baked?, wallReliefMaps: [WallPattern: TextureResource] = [:], wallReliefLoading = false
    var roadLoadingSince: Date?
    /// Pieces of road that were built before the graphs were there: they get theirs then.
    var plainRoads: [(entity: ModelEntity, look: RoadLook)] = []
    var roadProblem: String?
    var plantMaterials: [Int: any Material] = [:]
    /// The textured wall materials of the houses: key band * 100 + wall colour of the palette (the texture is baked on the CPU, on demand).
    var wallMaterials: [Int: any Material] = [:] { didSet { if wallMaterials.isEmpty { lookSerial += 1 } } }
    /// Counts how often the materials made on demand were thrown away: a texture that was prepared for the look before is of no use.
    var lookSerial = 0
    var hazeAmounts: [Float] = []
    var hazeColour = SIMD3<Float>(repeating: 1)
    private var hazeClock = 0.0
    var riderVariants: [MeshResource] = []
    var runnerVariants: [MeshResource] = []
    var appliedSport: LiveSport = .cycling
    var wheelMesh: MeshResource?, carWheelMesh: MeshResource?
    var riderFrame = -1
    var pendingApply: [() -> Void] = []

    // OpenStreetMap land cover
    enum OSMStatus { case loading, loaded, failed(Date) }
    var landCover: LandCoverMap?
    var osmStatus: [Int: OSMStatus] = [:]
    var courseKey = ""
    var courseSerial = 0
    var osmWaitStart: Date?

    // Download of the whole course in advance
    /// A map answer of the course that the cache gets in advance (`key` is the cache key, `position` the distance along the route).
    struct PrefetchItem {
        let key: String
        let position: Double
        let kind: Kind
        let index: Int
        enum Kind { case window, detail, roads, stairs }
    }
    var prefetchTask: Task<Void, Never>?
    var terrainPrefetchComplete = false
    var osmPrefetchItems: [PrefetchItem] = []
    var osmPrefetchDone = Set<String>()
    var osmPrefetching = false
    var osmPrefetchRetryAfter: Date?
    /// Changes with every course and every cleared cache, so that an answer of an older task is ignored.
    var prefetchSerial = 0
    var osmWater: [Int: OSMData] = [:]
    /// The ways the route can follow, from the land windows (only those with a surface) and from the detail pieces (all), and what the route
    /// follows in each 1 km piece (`RideWayMatcher`). Together they give `surfaces`.
    var windowWays: [Int: [RideWay]] = [:]
    var detailWays: [Int: [RideWay]] = [:]
    var waySamples: [Int: [RouteSurfaces.Sample?]] = [:]
    var surfaces = RouteSurfaces(fallback: .asphalt)
    var waterEntities: [Int: ModelEntity] = [:]
    var waterComplete: [Int: Bool] = [:]
    /// Where the ride goes through open water, by window.
    /// Rivers and streams by window, their materials by fog band, and how long the water has been running.
    var streamEntities: [Int: ModelEntity] = [:]
    var streamMaterials: [Int: any Material] = [:] { didSet { if streamMaterials.isEmpty { lookSerial += 1 } } }
    var streamClock = 0.0
    // Dense grass beside the way, in pieces of `GrassMesh.length` near the rider
    struct GrassPiece { var entity: ModelEntity?; var triangles = 0; var source: Int?; var hasLand = false; var isStale = false }
    var grassPieces: [Int: GrassPiece] = [:]
    var grassBuilding = false
    var grassRetryAfter: [Int: Date] = [:]
    /// What stands in the way of the grass, by detail piece, with what was known when it was made (`source`: the piece whose map it is from).
    var grassObstacles: [Int: (source: Int?, hasLand: Bool, obstacles: GrassMesh.Obstacles)] = [:]
    /// The textures of the finest terrain tiles, the pattern on them, and the materials that show it (unlit, lit), loaded once when the view starts.
    /// Tiles that are drawn before that get it afterwards; what went wrong is in the report, and the ground then has its colours alone.
    var groundTextures: [TileID: (base: TextureResource, mask: TextureResource)] = [:]
    var groundPattern: TextureResource?
    var groundMaterials: (unlit: ShaderGraphMaterial, lit: ShaderGraphMaterial)?
    var groundLoading = false
    var groundProblem: String?
    /// The drawn colours of the finest terrain tiles.
    var groundPictures: [TileID: GroundPicture] = [:]
    /// Goes up with every fine tile that is drawn: grass that was being built meanwhile is built once more.
    var groundSerial = 0
    /// The materials with moving blades (unlit, lit), loaded once; what went wrong with them (for the report). Without them the grass stands still.
    var grassMaterials: (unlit: ShaderGraphMaterial, lit: ShaderGraphMaterial)?
    var grassLoading = false
    var grassProblem: String?
    var grassMilliseconds = 0.0
    var waterFords: [Int: [ClosedRange<Double>]] = [:]
    /// For `ParticleGroup`: the puddles of each chunk, and what the wheels throw up now.
    var puddlePlaces: [Int: [PuddleMesh.Place]] = [:], thrownKind: GroundPuffKind?
    var waterBuilding: Set<Int> = []
    var waterTileCount: [Int: Int] = [:]
    var waterPieceCount: [Int: Int] = [:]
    // OpenStreetMap details (buildings, trees, streets, railways) in pieces of 1 km along the route
    var osmDetailStatus: [Int: OSMStatus] = [:]
    var osmDetailData: [Int: OSMData] = [:]
    var detailEntities: [Int: ModelEntity] = [:]
    /// The textured walls of a detail piece, one entity per wall colour.
    var detailWallEntities: [Int: [ModelEntity]] = [:]
    /// Wind turbine and windmill rotors of a detail piece: one entity each, turned about its hub every frame.
    struct SpinningRotor { let entity: ModelEntity; let axis: SIMD3<Float>; let radiansPerSecond: Float }
    var detailRotors: [Int: [SpinningRotor]] = [:]
    /// The traffic lights of a detail piece with an entity for each of the three lamps.
    var detailLights: [Int: [(light: TrafficLight, lamps: [ModelEntity])]] = [:]
    var rotorClock = 0.0
    /// The lifts of every detail piece; neighbouring pieces bring the same ones.
    var detailLifts: [Int: [LiftLine]] = [:]
    /// The lifts in the picture, each once, with an entity for every cabin or chair.
    struct DrawnLift { let line: LiftLine; var carriers: [ModelEntity] }
    var drawnLifts: [DrawnLift] = []
    var liftMeshes: [LiftCarrier: MeshResource] = [:]
    var liftClock = 0.0
    /// Where their triangles are counted in `chunkTriangles`.
    static let liftTriangles = -1_000_000
    var detailComplete: [Int: Bool] = [:]
    var detailBuilding: Set<Int> = []
    var detailTileCount: [Int: Int] = [:]
    /// How many elevation tiles have ever arrived. (Not how many there are: after a jump old ones go while new ones come, and the number can be the
    /// same again. Houses that were built on coarse heights then hung in the air for good.)
    var tilesArrived = 0
    // The other roads in the distance (every usual class within 1.5 km of a 4 km window)
    var osmFarStatus: [Int: OSMStatus] = [:]
    var osmFarStreets: [Int: [OSMStreet]] = [:]
    // The stairs near the route: the state of every 20 km question, and the stairs by detail piece (they are built with its mesh).
    var osmStairStatus: [Int: OSMStatus] = [:]
    var pieceStairs: [Int: [OSMStairs]] = [:]
    /// Stairs that the ride climbs, by detail piece: the rider stands on their steps.
    var detailClimbs: [Int: [StairMesh.Climb]] = [:]
    /// The lettering on the signs of a detail piece (shown near the rider only: nobody can read it from further away, and it has no fog bands).
    var detailLabels: [Int: ModelEntity] = [:]
    /// What the effects on the finished picture need to know.
    let picture = PictureState()
    /// The material that mirrors the sky, loaded once when it is wanted; the pictures of the sky for it; what went wrong with it (for the report).
    var mirror: ShaderGraphMaterial?
    var mirrorLoading = false
    var mirrorProblem: String?
    var mirrorSky: (sky: TextureResource, clouds: TextureResource?)?
    var waterMaterials: [Int: any Material] = [:]
    /// The land in the mirror of the lakes (render feature `mirror`; the old test switch shows the sky only).
    var landMirror: MirrorRender?
    var landMirrorMaking = false
    /// A running measurement (`LoadMeasure`).
    var probe: LoadProbe?, measuring: Task<Void, Never>?
    var waterSurfaces: [Entity] { Array(waterEntities.values) + Array(streamEntities.values) }
    var isBuilding: Bool { !pendingApply.isEmpty || !chunkBuilding.isEmpty || !meshing.isEmpty }
    var distanceNow: Double { distance }
    /// The sky in the wet road is a part of its shader graph.
    var roadMirrors = false
    var hasMirror: Bool { model.settings.reflections || model.settings.render.contains(.mirror) }
    /// The full colours of the table alone (one row): the meshes point at other rows when shadows are on.
    var mirrorColours: TextureResource?
    /// Whether the view has them switched on (set only on a change: a new effect compiles its shader again).
    var pictureEffectsShown = false
    /// Pictures since the view was made; the effects wait for some of them.
    var framesDrawn = 0
    var isDrawing: Bool { framesDrawn >= 20 }
    var farEntities: [Int: ModelEntity] = [:]
    var farComplete: [Int: Bool] = [:]
    var farBuilding: Set<Int> = []
    var farTileCount: [Int: Int] = [:]
    var appliedSettings = PlaygroundModel.Settings()

    // Motion and measurements
    var distance = 0.0
    var smoothedTarget: SIMD2<Double>?
    var crankPhase = 0.0
    var wheelAngle = 0.0
    var smoothedPitch = 0.0
    var smoothedLean = 0.0
    /// How fast the camera goes and turns, for the motion blur.
    var cameraMovement = CameraMovement()
    var lastHeading: Double?
    private static let crankFrames = 12
    var lastGround: Double = 800
    var streamingClock = 0.0
    private var metricsClock = 0.0
    var recorder = FrameRecorder()
    var waiting = 0.0
    var waitingNow = false
    var peakMemory = 0.0
    var worstThermal = 0
    var trianglesText = ""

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

    func resetSurfaces() {
        puffs.reset()
        clearConfetti()
        grassObstacles = [:]
        windowWays = [:]
        detailWays = [:]
        waySamples = [:]
        surfaces = RouteSurfaces(fallback: model.settings.surface)
    }

    func resetLandCover() {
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

    func groundHeight(east: Double, north: Double) -> Double {
        if let h = sampler?.height(east: east, north: north) { lastGround = h }
        return lastGround
    }

    /// The height of the road in the middle of the rider's lane. The ribbon is straight from the middle of the road to its edge, which is at most 0.6 m
    /// higher or lower (`SceneryChunk`): the wheels follow it and not the ground under it.
    func laneHeight(route: LocalRoute, at distanceAlong: Double, oncoming: Bool = false) -> Double {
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
    func roadHeight(east: Double, north: Double, at distanceAlong: Double) -> Double {
        let ground = groundHeight(east: east, north: north)
        let steps = detailClimbs.isEmpty ? 0 : detailClimbs.values.joined().map { $0.lift(at: distanceAlong) }.max() ?? 0
        return roadLevels.resolve(at: distanceAlong, ground: ground).height + steps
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

    // MARK: Work queue

    /// Creating meshes and textures has to happen on the main thread. To keep a frame short, finished work waits here and
    /// is applied in small portions (about 4 ms per frame) instead of all at once.
    func enqueue(_ label: String = "work", _ work: @escaping () -> Void) {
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

    // MARK: Helpers

    /// Makes meshes for the light of now (see there; also on other threads).
    var shaper: MeshShaper { MeshShaper(shadowShare: shadowShare, surfacesLit: surfacesLit, sun: environment?.sunDirection, flipV: model.settings.flipV) }

    func descriptor(_ data: MeshData, name: String, shaded: Bool = false, facesSun: Bool = false, receives: Bool = false) -> MeshDescriptor {
        shaper.descriptor(data, name: name, shaded: shaded, facesSun: facesSun, receives: receives)
    }

    func figureDescriptor(_ data: MeshData, name: String) -> MeshDescriptor { shaper.figure(data, name: name) }

    struct TextureFailure: LocalizedError { var errorDescription: String? { "Could not create a texture." } }

    /// Like `makeTexture`, without holding up the main thread.
    func loadTexture(rgba: [UInt8], width: Int, height: Int, mipmaps: Bool, alpha: Bool = false, isData: Bool = false) async throws -> TextureResource {
        let image = try await Task.detached(priority: .utility) { try Self.makeImage(rgba: rgba, width: width, height: height, alpha: alpha) }.value
        return try await TextureResource(image: image, withName: nil, options: .init(semantic: isData ? .raw : .color, mipmapsMode: mipmaps ? .allocateAndGenerateAll : .none))
    }

    func makeTexture(rgba: [UInt8], width: Int, height: Int, mipmaps: Bool, alpha: Bool = false, isData: Bool = false) throws -> TextureResource {
        let image = try Self.makeImage(rgba: rgba, width: width, height: height, alpha: alpha)
        let options = TextureResource.CreateOptions(semantic: isData ? .raw : .color, mipmapsMode: mipmaps ? .allocateAndGenerateAll : .none)
        return try TextureResource(image: image, withName: nil, options: options)
    }

    nonisolated static func makeImage(rgba: [UInt8], width: Int, height: Int, alpha: Bool) throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: (alpha ? CGImageAlphaInfo.last : CGImageAlphaInfo.noneSkipLast).rawValue), provider: provider, decode: nil,
                                  shouldInterpolate: true, intent: .defaultIntent) else { throw TextureFailure() }
        return image
    }

}
