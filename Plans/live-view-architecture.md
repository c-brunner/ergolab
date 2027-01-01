# ErgoLab live view: renderer architecture

Status: 30 Dec 2026. This is the technical reference for the **detailed renderer** of the live view (the 3D scene that shows the ride). It collects the decisions, the restrictions and the features in one place.

How this file relates to the others:

- `Plans/live-view-plan.md` says **what** is wanted and in which order (look, phases, risks, open decisions).
- `Plans/live-view-progress.md` is the **log** (what was done when, what is open, what to send next).
- `ARCHITECTURE.md` section 9.2 (copy: `Plans/ergolab-architecture.md`) holds the **long, dated notes** per change, with every tuning number and every test name.
- **This file** is the **structured overview**: how the renderer is built, why, and where it stops. When a decision or a limit changes, change it here in the same commit as the code.

**How it was written:** the structure, the constants of the scene (rings, chunk length, look-ahead, settings, palette size, threading, frame budget) were checked against the code at commit `1aaf703`; the behaviour of each Kit builder is taken from the dated notes in `ARCHITECTURE.md` 9.2 and was not re-read line by line. If the two disagree, the code wins and this file needs a fix. Items marked **(device)** have not been looked at on a device yet: they compile and pass their unit tests (569 tests in the package on 20 Dec), nothing more is known.

---

## 1. Goals and hard constraints

| # | Constraint | Consequence for the design |
|---|---|---|
| C1 | Platform iOS 27, RealityKit (engine decision of 18 Dec: stay on RealityKit, measure first) | No custom Metal renderer, no Unreal/Unity/Godot; scenery is plain `MeshResource` + `UnlitMaterial` |
| C2 | Baseline device iPhone 15, Release build | Success criteria of the spike: 30 fps average, memory under about 1.5 GB, thermal state not "serious" in 30 minutes |
| C3 | Only free data, **no API keys, no accounts, nothing secret in the repository** | Elevation from AWS Terrarium tiles; everything else from public OpenStreetMap Overpass servers; keyless |
| C4 | The public servers are for light use | One request at a time, long cache, server list with pauses, whole-course prefetch; a wide release needs an own extract or server (plan section 3) |
| C5 | The assistant that edits the repository cannot compile | Logic that can be tested lives in the Kit (`Sources/ErgoLabKit/LiveView`, SwiftPM, no RealityKit) and is unit tested; the App side stays thin |
| C6 | No registered names or protected designs of others | Stylised, original look ("in the spirit of" other apps only in general terms); credits screen; see `Plans/release-rights-review.md` |
| C7 | The real live workout must not change | The renderer runs in the **Playground** tab with its own simulated ride; the HUD is postponed until the engine question is settled |
| C8 | Same place must always look the same | All "random" choices come from hashes of the position (deterministic), never from a running random generator |

## 2. Decision record

| Decision | Why | Alternatives rejected | Date |
|---|---|---|---|
| Stay on RealityKit; tripwires for looking at another engine (first an own Metal renderer, no longer Godot, 31 Dec): under 30 fps average after cheap fixes, thermal "serious" within 30 min, memory above about 1.5 GB, a look RealityKit cannot give | Native, no licence or size cost; checked again on 31 Dec with sources: `Plans/engine-review.md` | Unreal, Unity, Godot, own Metal, map SDKs | 18 Dec |
| **Everything is unlit** (terrain, road, plants, houses, figure): flat colours from tables, no lights on the scenery | Lit with sun + glow + tone mapping the trees looked white in clear weather and the figure washed out; unlit gives full control and costs nothing. Since 31 Dec the shader nodes of ground and road add relief, shine and snow light to that colour themselves; real lamps shine only with soft shadows, sun shadows or the light of the sky (off) | Real lighting, PBR, shadows from the engine | 19 Dec, changed 31 Dec |
| **Test: sun shadows on unchanged colours** (switch, off): ground and road = glow + sun share with normals that face the sun; casters = lit material, black to light, glowing with its texture | Real shadows without the washed-out look of 19 Dec: no environment light, no shading by the light; sunny places look as unlit | Full PBR (look changes, needs new textures); baked object shadows (static, coarse) | 28 Dec, decision after the device run |
| Light, shadow, fog and relief are **baked into textures on the CPU** (`GroundBaker`, `SkyBaker`) and into per-distance colour tables | No shader work, deterministic, testable in the Kit | Custom materials / Metal shaders | start of spike |
| Fog without a shader: scenery entities are sorted into **5 distance bands**, each band has its own pre-mixed colour table | Works with `UnlitMaterial`; clear days cost nothing (no extra materials) | Per-vertex fog, post-processing | 18 Dec |
| One flat-shaded mesh per **250 m route chunk** sharing one palette texture; plants are real geometry, no sprites | Few draw calls, one material, easy to rebuild a chunk when new map data arrives | Instancing, billboard trees | start of spike |
| Terrain detail by the **distance to the route**, fixed per place | Same ground near the road with far fewer triangles; no popping, no rebuilding, the height lookup stays exact | Distance to the rider; error-driven grid (RTIN); `LevelOfDetailComponent` (objects would float when a level changes) | 28 Dec |
| Terrain in three rings (zoom 14 / 12 / 10); where a finer tile is drawn the coarse one has a hole, sewn to its edge (28 Dec) | Cheap horizon, no steps or gaps between rings | One uniform mesh, tiled LOD with morphing; coarse rings lowered under the fine one (until 28 Dec: walls on mountainsides) | start of spike, 28 Dec |
| The ride's road is **the route**, cut as a shallow trench into the fine terrain (0.8 m within 9 m, gone at 24 m) | The terrain triangles cut corners of the elevation data and covered the road | Raising the road, a road decal | 19 Dec |
| `TerrainSampler` interpolates on the **same two triangles** as `TerrainMesh` (diagonal SW to NE) | A bilinear blend let objects hover or sink by metres on steep slopes | Bilinear height | 19 Dec |
| Ground colour from **OpenStreetMap land cover** (20 m cells, one byte per cell, fixed priority), altitude/slope/season rules only where the map has no answer | A pine forest in the middle of a town came from the altitude rule | Pure altitude rules; aerial photos (licence, size) | 18 Dec |
| **Two Overpass requests per area**: light land window (4 km) and detail pieces (1 km) | One 4 km request was about 9 MB in a town and never finished | One big query | 18 Dec |
| Map answers and elevation tiles in a **persistent, size-limited cache** (default 2 GB, up to 8 GB, LRU) in `Application Support`, excluded from backup | Second ride needs no network; the system may empty `Caches` | `Caches` folder | 19 Dec |
| **Whole course is prefetched** in the background after opening (elevation tiles first, coarse before fine; then map answers nearest ahead of the rider first) | No waiting while riding, kind to the servers | Fetch on demand only | 19 Dec |
| Only **8 s** wait for map data while riding (45 s at the start or after a jump), what arrives later is built in | A slow server stopped a 70 km/h rider for 91 s in 10 min | Wait for every answer | 19 Dec |
| Meshes and textures built in **background tasks** (since 31 Dec also the RealityKit meshes and ground textures themselves, `MeshShaper`), applied on the main thread in **4 ms slices** per frame | No frame stalls when a tile or chunk arrives | Build on the main thread | 18 Dec |
| **Lamps, signs, furniture only from the map** (no guessed street lamps) | The owner asked: what is drawn exists | A lamp every 32 m in towns | 20 Dec |
| Lakes: flat surface at the lower quarter of the shore heights + 0.25 m; slope water and wide rivers draped (0.35 m above terrain, a wide river on a level of its own (`RiverLevel`, 1 Jan 2027); level parts in large triangles without open joints since 31 Dec); water **never on a steep hillside**; outlines that swallow the road are dropped | Pale sheets and floods over towns in screenshots | Draping everything | 19 Dec |
| The ride's way follows the map: ten kinds of path (grass track, sand and mud since 29 Dec) beside the two roads, read from `surface`, `tracktype`, `sac_scale`, `width`; one profile along the route (`RouteSurfaces`) for width, lift and cut | Trails were 6 m asphalt with lane lines, because paths rarely have a `surface` tag; a 1.4 m path floated 1.25 m above the ground with the lift and cut of a road | Alpha blending of the edges (sorting), a new map query (all courses would load again) | 28 Dec |
| Big lakes (more than 300 outline points) are filled in **3 m rows** from the full outline, clipped to the window | The 300-point reduction cut across bays and the built-up shore | Reduce the outline | 19 Dec |
| The ride's **road is levelled through bridges and tunnels**; rider and camera stand on the levelled road | On a bridge the rider stood in the valley | Terrain height for the rider | 20 Dec |
| Settings reduced: land cover, glaciers, water, other roads, road surface from the map and the download in advance are **always on**; shading, plant shadows, heat governor and "map turns" removed | Fewer paths to test and explain; owner's review | Switches for everything | 20 Dec |
| Automatic quality by thermal state **removed**; the thermal state is only measured | Owner's request; one quality | A governor | 20 Dec |
| The Kit stays **engine-neutral** (`MeshData`, byte arrays for textures, no RealityKit types) | Testable without a device; keeps an engine change possible | Kit builds `MeshResource` | start of spike |
| `overpass-api.de` removed from the server list; own `User-Agent` | Meant for the OSM community, not for apps (rights review) | Using the main server last | 20 Dec |

## 3. Layers and data flow

```
 Course (GeoPoints) ──► LocalFrame (metres, east/north, origin = first point)
                        └► LocalRoute (resampled every 3 m, smoothed, distance along)
                                │
   Terrarium tiles ─► TerrainTileLoader ─► HeightTile ─► TerrainSampler ──┐  (same triangles as the mesh)
   (z14 / z12 / z10)        │ cache                                       │
                            ▼                                             ▼
   Overpass ─► OverpassLoader ─► OverpassParser ─► OSMData ─► LandCoverMap (20 m cells)
   land window 4 km │ details 1 km │ roads 4 km        │         │
                    ▼ cache                           │         ├─► GroundBaker  (ground/road/sky textures)
                                                      │         ├─► WaterMesh
                                                      │         ├─► SceneryChunk (250 m: road, rails, plants, tunnels, bridges, signs)
                                                      │         └─► BuildingMesh, StreetMesh, JunctionMesh, FurnitureMesh, ...
                                                      ▼
                                      MeshData / RGBA bytes   (Kit, engine-neutral)
                                                      │
                  background task ────────────────────┘
                                                      ▼
   PlaygroundScene (App, RealityKit): descriptor(...) ► MeshResource ► ModelEntity, materials, haze bands, camera, figure
                                                      ▼
   work queue (4 ms per frame) ► scene graph ► screen; PlaygroundModel (settings, metrics) ◄► PlaygroundView
```

The rule that holds the design together: **the Kit builds data, the App only uploads it.** A mesh builder gets a route, a height function and parsed map data, and returns `MeshData` (positions, normals, uvs, indices) plus a count of what it had to skip (usually "terrain height not loaded yet"). The scene builds again when the missing input arrives.

## 4. Module map

### 4.1 Kit (`Sources/ErgoLabKit/LiveView/`, unit tested, no RealityKit)

| Area | Files | Role |
|---|---|---|
| Frame, tiles, route | `LiveViewBasics` | `LocalFrame` (local metres), `TileMath`, Terrarium decoding, `TerrainSampler`, `LocalRoute` (smoothing, `distanceToRoute`, `nearest`), `ChaseCamera` |
| Environment | `LiveEnvironment`, `LiveNoise` | Season, snow line, tree line (1,900 m in the Alps), sun position, time of day, noise |
| Ground, sky | `GroundBaker`, `GroundDetail` (`GroundGraph`: grain, stones and rock layers, fog by distance), `RoadDetail` (`RoadGraph`: chippings, cracks, rain rings), `NightSky` (stars, moon, `HighClouds`), `LampLight`, `FallingLeaves` (`LeafGraph`), `FieldLife` (cows, sheep, bales, leaves on the ground), `WaterShine` (`WaterShineGraph`: sun glitter, foam along lake shores), `BikeLight` (beam, red light), `ChimneySmoke` (`SmokeGraph`), `BirdFlight`, `ValleyMist` (`MistGraph`), `SettlingSnow`, `CloudShade` (`FarGroundGraph`: shadows of clouds), `Rainbow`, `HighFlight` (aircraft with trails), `HotAirBalloons`, `ReedBelt`, `LakeBoats`, `HerdLife` (how cows and sheep move), `Blossom`, `MeadowInsects` (`MeadowInsectGraph`: butterflies, fireflies), `AlpineGlow`, `ShootingStars`, `BoatWake`, `AlpineAnimals` (marmots, chamois), `MilkyWay`, `SunGlare`, `Paragliders`, `SnowDrift`, `LeafWhirl`, `WaterBirds`, `RoeDeer`, `LakeIce`, `NightLights`, `FinishCrowd`, `WaterRings`, `SkyLights`, `SmallFliers`, `WinterDetails`, `WaterJets`, `YardLife`, `TrailDog`, `Herons`, `VillagePlaces`, `HouseCat`, `Chickens`, `GardenTables`, `HouseLights` (`Televisions`, `EaveLights`), `SkyPatch`, `NightShiningClouds`, `EarthShadow`, `LensClouds`, `Satellites`, `SheetLightning`, `WoodEdge`, `Beehives` (`BeeGraph`), `RaisedHide`, `LogPiles`, `WaterLilies`, `Paddlers`, `RoadPosts`, `HeavyVehicles`, `ParkedCars`, `WildLand`, `GoldenEagle`, `Swallows`, `FieldCrows`, `Fox`, `Hare`, `SkyWeather`, `CloudDetail` (`CloudLook`, `CloudGraph`: the clouds), `CoarseTerrain` | Ground/road/sky textures as RGBA, relief shading and cast shadows, haze, holes in the coarse rings |
| Meshes, palette | `MeshBuilders`, `FigureParts` | Terrain with skirts, road ribbon, sky dome, beams, cones, lofts; `ObjectPalette` (61 colours), figure colours |
| Route scenery | `SceneryChunk`, `RoadLevels`, `KilometreSign` | 250 m chunks: road, guard rails, plants, markers, bridges, tunnels, pavements, kilometre signs; `SceneryRules` |
| Grass | `GrassMesh` (`GroundPicture`, `GrassGraph`) | Dense grass near the rider in the colours of the drawn ground, its moving material |
| Plants from close by | `PlantDetail` (`PlantGraph`) | Pattern of leaves, needles and bark, height above the foot for the wind, the material |
| Map data | `LiveOSM` | `OverpassQuery` (query text), `OverpassParser`, `OSMData` and its element types, `LandCoverMap`, `OSMWindows`, `OSMDetails`, `BuildingColours` |
| Map objects | `BuildingMesh`, `WallTexture`, `StreetMesh`, `JunctionMesh`, `SidewalkMesh`, `BridgeMesh`, `TunnelMesh`, `LevelCrossingMesh`, `PierMesh`, `WaterMesh`, `StreamMesh`, `StreamTexture`, `BarrierMesh`, `TrafficSignMesh`, `FurnitureMesh`, `LandmarkMesh`, `WireMesh`, `CliffMesh`, `CropMesh` | One builder per kind of object |
| Figures | `RiderMesh`, `RunnerMesh`, `CockpitMesh`, `RiderMotion` | Cyclist, runner, first-person parts, pose and lean |
| Junctions | `LaneArrows` (`OSMTurnLanes`, `TrafficLight`) | Arrows on the ride's lane, traffic lights that change |
| Other roads | `StreetTexture` (`StreetLook`), `StreetMesh.Result.roads` | One texture with all road looks side by side (lines, asphalt, gravel, footpath, each also with snow); one mesh and one material per piece of the map |
| Bridges over the ride | `Overpass` | Decks that cross the ride are raised (4.6 m clear, or onto the roof of the ride's tunnel); tracks and streets climb to them on ramps |
| Traffic and people | `RailTraffic` (tracks, trains, `CrossingGate`), `RoadTraffic` (oncoming cars, cyclists: `RoadCyclist`, motorcycles and tractors: `RoadVehicles`), `TrailWalkers` (`HikerMesh`) | Small simulations: the Kit moves them and builds the meshes, the scene only places entities. Decisions: nothing appears or goes in plain view (fade, or far away); neutral looks without makes or real liveries; a train never starts when the rider could be on the crossing |
| Finish | `FinishGate`, `FinishConfetti` | Banner and line; confetti as a function of time |
| Picture | `PictureShader`, `ReflectionGraph` | Metal code and parameters of the effects on the finished picture; the node graph of the sky mirror |
| Weather | `Precipitation`, `Thunderstorm` | Rain/snow tile, strikes, flash, bolt, thunder and rain sound samples |
| Cache and prefetch | `CachePolicy`, `CoursePrefetch` | Size limit, LRU trimming, which tiles a course needs |

### 4.2 App (`App/Playground/`, RealityKit)

| File | Role |
|---|---|
| `PlaygroundScene` (about 1,900 lines) | The renderer: scene graph, streaming, materials, haze bands, camera, rider, weather, work queue, metrics, report |
| `PlaygroundView` | Screen, controls, side map, status box, flash veil |
| `SceneGroup`, `SceneStage`, `SkyGroup`, `AnimalGroup`, `VillageGroup`, `RoadGroup`, `LandGroup` | Groups of features outside the scene file, and what they may read and draw; new features go here |
| `PlaygroundModel` | `Settings`, speed, cadence, camera mode, sport, live metrics |
| `TerrainTileLoader`, `OverpassLoader`, `LiveDataCache` | Network and disk (actors/async), server list, retries, cache |
| `PictureEffect` | Passes on the finished picture (test) |
| `LiveSound`, `AudioSessionControl` | Thunder, rain, tyres, footsteps and wind (the only audio engine of the live view), audio session on its own serial queue |

## 5. Frames, route and heights

- **Local frame:** metres, east/north from the course's first point (`LocalFrame`); a new course has a new frame, so `setCourse` throws away the sampler and tile status (an earlier version kept them and every later course found no terrain).
- **Route:** the course is resampled every 3 m (`stationSpacing`) and **smoothed** with (1, 2, 1)/4, 3 passes, ends fixed, then distances are scaled back to the unsmoothed length so the rider's distance still matches the course. Routing services produce jogs around kerbs and roundabouts that fold a 6 m ribbon.
- **Height:** `TerrainSampler` reads the loaded Terrarium tiles; it interpolates on the **same triangles** as the mesh. For objects the foot point also subtracts the road trench at its distance and sinks by `min(tan slope, 1.5) x reach` (trees 15 % of the crown radius, boulders half their size).
- **Road height:** `RoadLevels` (`make`, `resolve(at:ground:)`, `darkness(at:)`) gives the height of the levelled road on bridges and in tunnels; `roadHeight(east:north:at:)` in the scene uses it for the rider, its pitch, the camera and the look-at point.
- **Nothing grows on the road:** every plant and rock is checked against the whole route (`distanceToRoute`, grid lookup, cell 24 m), so another leg of a hairpin gets no trees.

## 6. Data sources and loading

### 6.1 Elevation

- AWS "Terrarium" tiles, zoom **14** (about 6.5 m grid, fine), **12** (about 100 m) and **10** (about 800 m). Rings of 3 x 3 tiles around the rider; the fine ring also covers the route from 200 m behind to 2.2 km ahead (at most 14 fine tiles, `maxNearTiles`). For every wanted tile the east, south and south-east neighbours are fetched too (cell edges).
- Failed tiles are tried again after 8 s while riding, after 30 s in the prefetch; a tile that failed does not block the ride start.
- Restriction: no aerial photos; the terrain colour is computed.

### 6.2 OpenStreetMap through Overpass

Four kinds of request, all keyless, one at a time, in this order: land window under the rider, details under the rider, details up to 2.5 km ahead, land windows up to 6 km ahead; roads (third kind) and stairs (fourth) after that.

| Request | Cut | Content | Cache key |
|---|---|---|---|
| Land window | 4 km along the route, 1.5 km padding | land use, water, waterways, roads that have a `surface` tag | `-w<k>-v6` |
| Detail piece | 1 km, corridor point every 100 m | buildings (250 m), trees and tree rows, streets, railways, platforms (300 m), built-up and open areas touching the strip, plus all map objects of section 11 | `-d<j>-v6` |
| Road window | 4 km, point every 150 m, `around:1500` | the usual road classes only (no footways, paths, service) | `-r<k>-v1` |
| Stairs | 20 km, point every 60 m, `around:120` | `highway=steps` | `-s<k>-v1` |

- **Servers** (in this order; for Europe first `ovp.dresel.systems`, then `overpass.private.coffee`, `overpass.kumi.systems`): 4 queries at a time per address; HTTP 429 pauses a server for 10 minutes, a busy or error page for 2 minutes; a second round after 4 s on 429/502/503/504. `overpass-api.de` is not used (rights review). Request header `OverpassLoader.userAgent` names the app and the repository.
- **Fallback:** if the full query fails on every server, a light query without buildings is asked (`...-light`); the failure text shows the server's remark, not its HTML.
- **Waiting:** the rider's first window and piece are awaited (45 s at the start, 8 s while riding) before terrain and road are built; later arrivals rebuild only what they cover (road chunks of that piece; the terrain is not rebuilt).
- **Parsing** (`OverpassParser`): ways, multipolygon relations (pieces joined to rings, inner rings kept as holes), waterways, all objects of section 11; outlines that **engulf more than 120 m of the route** are dropped (a wrong closed way flooded a town).
- **Land cover** (`LandCoverMap`): 20 m cells, one byte, priority water > glacier > rock > scree > forest > scrub > urban > meadow > farmland; a disc of the house size plus 6 m around each building is cleared (no plants in a house); glaciers never cover the route (12 m) or mapped roads (10 m); boxes that were asked are remembered (`markSurveyed`) so the altitude rule guesses **no** trees there.

### 6.3 Cache and prefetch

- Files in `Application Support/LiveView/{terrain,osm}` (`LiveDataCache`), excluded from backup; an old cache from `Caches` is moved once.
- **Limit** 0.25 to 8 GB (default 2 GB, `UserDefaults` `liveViewCacheLimitGB`); when over, the least recently used files go until 85 % (`CachePolicy.trimTarget`); checked at the start, after every 32 MB written and when the slider is released; a read marks a file as used at most once an hour.
- A stored map answer is checked only by its end (`looksComplete`); answers are checked when written.
- **Prefetch** (always on): `CoursePrefetch.terrainTiles` lists every tile the scene can ask for (tile under each route point every 500 m, 100 m at zoom 14, its eight neighbours and the east/south/south-east neighbours of those; coarse first; about 60 to 70 fine tiles per 20 km); map answers one at a time with the same key as the ride; no parsing, no memory. Status box: "Course into the cache: tiles x of y, map a of b".
- Not done: "only on Wi-Fi" switch, size estimate before the download.

## 7. Terrain renderer

- **Rings:** zoom 14 (skirt 100 m, haze 0), zoom 12 (step 4, skirt 250 m, haze 30 %, only 15 % of that within 2.5 km of the route, full from 7 km), zoom 10 (step 4, skirt 250 m, haze 62 %, texture stride 2). No ring is lowered. Terrain textures are clamped at the edge.
- **Fine grid by distance to the route** (`TerrainDetail`, 28 Dec): a zoom 14 tile is cut into 16 x 16 blocks of 16 pixels; step 1 (about 6.5 m between vertices) within 150 m of the route, step 2 to 500 m, step 4 beyond. A full tile had 135,168 triangles; in the unit test a tile crossed by a straight road has 57,472 and one away from the road 9,216. The step depends on the route and not on the rider, so a tile never changes while riding and `TerrainSampler` (which asks the same `TerrainDetail`) returns the drawn surface everywhere. Where two steps meet, the finer block's border vertices lie on the coarser edge and the coarser triangles are split at them (watertight, tested). The Playground switch replaces step 1 by 2 near the road (settings are not stored between launches). **(device)**
- **Road trench:** `SceneryRules.roadTrench` lowers the fine terrain 0.8 m within 9 m of the route, smoothly to nothing at 24 m.
- **Shallower under paths** (28 Dec): `RouteSurfaces.trench` takes 0.12 m instead of 0.8 m under a path (blended over 25 m inside the path; the deepest cut counts where legs pass close by). The terrain tiles, foot points of plants and things, ribbon, rider and camera all ask the same profile.
- **Holes in the coarse rings** (`CoarseTerrain.Cover`, `CoarseMesh.cut`, 28 Dec): a finer tile is exactly one of 4 x 4 blocks of the coarse tile below it; blocks whose finer tile is *drawn* (not just wanted) are left out, and the border vertices take the finer heights, one per coarse height pixel. The cut follows in the same main-thread job as the finer tile's arrival or removal. Exact away from the route; within 500 m of it the finer grid has more vertices, and the skirts close those small gaps. The zoom 12 texture is refined to 6.5 m per pixel within 3 km of the route and 13 m beyond (`bakeRefined`, about 5.6 and 1.4 MB each with mipmaps); its fine structure is made up from noise and height, only the shape is real. Known: rock faces can show a faint regular pattern (rock layers of 11 m on 6.5 m pixels). **(device)**
- **Ground texture** (`GroundBaker`): colour from land cover class, altitude, slope, noise, season and sun; relief shading and cast shadows baked in, with a soft lower limit for dark ground by day (`SunLight.lifted`, 1 Jan 2027; `SnowGlow.levels` must use the same light) (shadows stop under heavy cloud via `sunVisibility`); haze per ring. Classes: forest floor, meadow, field patchwork, scrub, scree, rock, glacier, lake, ice in winter.
- **Texture orientation:** `Settings.flipV` (default on) exists only because RealityKit's texture origin has not been confirmed on a device. Decision pending (open decision 5 in the plan).
- **Mesh upload:** `MeshDescriptor` with positions, normals, uvs, triangles; a terrain tile is one `ModelEntity`.

## 8. Route scenery (`SceneryChunk`, 250 m chunks)

A chunk is built for the part of the route from 300 m behind to 1,500 m ahead of the rider (`lookBehind`, `lookAhead`), one at a time; a build that has not reported after 30 s is dropped (counted as a failed try). **The ride waits** while the chunk 60 m ahead is not built **and** the fine terrain tile under that spot and the spot 60 m behind it is not drawn (`roadReady`, `groundReady`); the status line says why (`waitReason`).

| Part | How | Restrictions |
|---|---|---|
| Road ribbon | Station every 3 m, 0.45 m above the ground (`roadLift`), on paths 0.12 m; one mesh per stretch of one surface (`SceneryChunkData.roads`); surface and width from `RouteSurfaces` (the way of the map that the route follows, sampled every 5 m; the Road picker where nothing is mapped): asphalt 6 m, gravel 4.5 m, and ten kinds of path from 1.4 to 3 m | Ragged edges are an alpha cut-out (`opacityThreshold` 0.5 with a constant opacity of 1: an opacity *texture* is read from the red channel) |
| Puddles | `PuddleMesh`: in rain on natural paths (on mud always) that climb less than 10 %, in the colour of the sky | A mesh, not the texture, which repeats every 12 m; asphalt has puddles only with the reflections test switch |
| Path details | `TrailMesh`: stones in and beside rocky trails, roots, ferns, logs on forest trails, beams under a boardwalk, a red-white-red mark every 150 m | Near form of a chunk only (within 200 m) |
| Guard rails, marker posts | Rails at drops, red-and-white posts every 24 m, never where a rail runs; posts are solid square posts (an upright beam gets its own depth axis) | Posts are not turned to the road direction (square) |
| Trees | Kinds by altitude (`broadleafShare`: 92 % broadleaf up to about 760 m, mixed to about 1,400 m, conifers only above; larches among conifers from 72 % of the tree line; crowns narrow near the tree line); near conifer about 85 triangles, far one cone; near broadleaf trunk + flared foot + 4 branches + 7 blobs, far one blob; mapped trees (`natural=tree`, rows every 7 m) use the same rules and the mapped height; leaves, needles and bark from close by, trees lean in the wind (`PlantDetail`, 29 Dec) | Only in forest or unmapped ground; none on water or in surveyed non-forest cells; the plant density slider scales everything |
| Undergrowth | Bushes (30 % of near trees), grass clumps of 3 blades, flower meadows in spring/summer (noise patches, bunches of 5 blooms in 5 colours), boulders, krummholz | Seasons change colours (autumn larches, winter snow caps) |
| Dense grass (`GrassMesh`, not part of the chunk) | Pieces of 20 m from 25 m behind to 95 m ahead, 11 m on each side; blades start in the colour of the drawn ground and move in the wind (`GrassGraph`) | On residential land only on the made-up patches of lawn (`GroundClassifier.lawn`), short; none on rock, snow, streets, rails, houses, water; beyond it only the clumps of the row above |
| Bridges (ride's road) | Road levelled between the ground heights at the ends, concrete slab 0.9 m, pier every 24 m where the ground is more than 2 m below, parapets = guard rails | Stretch must be at least 6 m, parallel (cos at least 0.8), search range chunk + 400 m (3 km for tunnels), cut stretches dropped |
| Tunnels (ride's road) | Road levelled straight between portal heights but never above the ground; the ground inside the tube is cut out (`TunnelCut`, 1 Jan 2027); tube per station pair (walls, floor beside the road, roof 5.2 m, light strips every 12 m), portal frame; sun light dimmed to a tenth, faded over 15 m before the portal | No echo, no change of light at the portal beyond the dimming; a chunk that only starts inside draws no portal |
| Pavements (ride's road) | 1.9 m strip with a 0.14 m kerb on the tagged sides (`sidewalk`, `sidewalk:*`), street within 8 m running the same way (cos at least 0.8) | Not on bridges, in tunnels or where the ground drops away |
| Kilometre signs | Yellow board 2.4 x 1.5 m on two posts, 4 m beyond the right edge, 0.7 m seven-segment digits and "km" | No distance-to-go, no miles; the last three digits of a bigger number |
| Finish gate (`FinishGate`) | Chequered line over the last 2 m of the route and a red banner on two posts (bottom edge 5.2 m over the road, at least 12.8 x 2.6 m, chequered strips, FINISH in 1.6 m letters from a 5 x 5 font of its own) facing the oncoming rider; built into the chunk that holds the end of the route | Left out in a tunnel or where heights beside the road are missing; no flags, no overlay, no start gate **(device)** |

**Two plant meshes per chunk** (`SceneryDetail`, 28 Dec): `objects` in full and `distant` with the same things in simpler form (conifer 4 tiers of 6 faces, broadleaf crown blobs of 8 faces and no branches, one cone per grass clump or flower patch; about 60 % fewer triangles in summer, 40 % in winter). The full mesh is shown while the chunk's road is within 200 m of the rider over the ground (230 m to switch back; hairpins count), checked every 0.5 s. Both meshes stay in memory; the second is uploaded as its own job. Bare winter trees, posts, signs and rocks are the same in both. Not `LevelOfDetailComponent`: it measures the camera distance to an entity, which is too coarse for a chunk 250 m long and over 500 m wide. **(device)**

Determinism: positions, kinds, colours, storeys, shutters, chimneys all come from hashes of the place.

## 9. Materials, lighting, fog

- **Object palette** (`ObjectPalette`): one colour per texel, rows for shading; row 0 is the full colour. Scenery always uses row 0 (the fixed-light shading option was removed). Palette has 61 colours (`ObjectPalette.count`: frames, trims, flowers, wall colours, rock colours...).
- **Materials:** all `UnlitMaterial`. Road textures per surface; one palette material; wall textures per wall colour; clouds alpha-blended; precipitation transparent and double-sided.
- **Figure:** own colour table (`figureShadedRGBA`) with a texture coordinate that follows the direction of each vertex normal (`shadeCoordinate`), sampled between rows, so round parts get soft shading although unlit. Always on, never fogged, never toned by season or weather.
- **Sun:** one `DirectionalLight`; it does not light the unlit scenery, but dims in tunnels (`currentSunIntensity`), under cloud (`sunVisibility`) and flashes in thunderstorms (up to +30,000 lux). Dusk darkening of ground/road/objects uses `SunLight.unlitFactor`.
- **Sun shadows (test, switch off by default):** `Shadow(.automatic(maximumDistance: 120), depthBias: 3)` with `cascades = .fixed(4, bias: -0.5)`; `SunLight.shadowShare` sets the strength; light 3,140 lux x share, no tunnel dimming or flash while on. Facts found in the simulator: unlit materials cast no shadow; an emissive *colour* replaces the emissive texture (keep it black); face culling makes no visible difference; cascades do for thin things (with one map the rider's shadow is a soft patch, with bias 8 it is gone). Measured on screenshots with the switch on and off: houses 1.00, open ground 1.03 to 1.07 times the light. All scenery receives (second table row; walls with their texture): `SunLight.facing` sets the light of a face to 1 towards the sun and 0 away from it, smooth between a cosine of 0 and 0.25; faces with normal.y > 0.9 are always sunny. The figure and turning blades are not lit. Bias: 2 without cascades left fine stripes on roofs under a 7 degree sun, 3 with four cascades does not. Cost: 4 to 5 ms more graphics time a frame in the simulator (Mac graphics chip: Wörthersee km 23.5 5.0 to 9.4 ms, Bruck about 7 to 12 ms), not a forecast for the phone; each cascade draws the casters again. Terrain does not cast (its shadows are in the ground texture). Off in fog (materials per haze band stay unlit). **(device: frame rate, heat, flicker while riding)**
- **Colour table orientation:** RealityKit's v runs from the bottom of the image, so table rows go through `tableRow` (28 Dec; before, all palette objects used the darkest row, 58 %).
- **Sun disc:** an emissive sphere (intensity 6, radius 0.6 degrees) at 119.5 km, between sky and cloud dome. `BloomComponent` was tried on the disc and on the whole scene (all scopes, intensity up to 100): no visible effect in the simulator, left out.
- **Fog bands:** `SkyConditions.hazeBandEdges` 120 / 250 / 450 / 800 m, distance from the rider to the nearest point of the entity's bounds, re-sorted every 0.5 s; each band has its own palette table, road texture (cached per band and surface) and wall materials (`HazeTint`); amount `fog x (1 - exp(-d / (900 - 600 x fog)))`, at most 0.95. Clear days create no extra materials. Restriction: a mesh crossing a band edge changes colour in one step (fine enough for 250 m chunks, to be judged on a device).
- **Wall textures:** `WallTexture.bake` makes 128 x 128 seamless tiles (plaster, brick, stone, wood, concrete, glass), 4 m per tile, mipmaps; the building mesh sends wall quads to one mesh per wall colour with tile uvs; the rest of the house stays in the palette mesh. Detail is a few percent brightness around the palette colour. Relief: `WallRelief` (31 Dec), shaded into the picture, as a real normal map with the light of the sky.

- **The twelve render features (31 Dec 2026, `RenderFeature`):** a switch for each on the Playground screen; how each works, its restrictions and its cost are in `ARCHITECTURE.md`. All are on from the start, with the picture effects (31 Dec, decision of the owner). Shade under a low sun is kept readable: `SunLight.shadowShare` (sine at least 0.2) and `GradingLook.lowSun` (dark tones not pressed down). **(device: all of them)**
- **Picture effects (switch, on from the start):** `PictureEffect` (`PostProcessEffect`) runs the passes of `PictureShader` (Kit, Metal code as text, compiled at run time): distances at half size (16 bits, logarithmic), contact shadows at half size from them, sun rays at quarter size, then both on the picture with own edge smoothing, contrast and colour, then the blur; the last pass also grades the colours. Restriction: RealityKit gives the depth only with `antialiasing = .none` (otherwise it is all 0). Set only when the switch changes (`applyEffects`), because a new effect compiles again. No `.metal` file: the Metal compiler is a separate Xcode download. **(device: frame rate, heat, flicker of edges while riding)** Passes at a smaller size read the depth by pixel number, never with a sampler: the places lie on pixel borders, and the rounding (different per screen size) drew dark lines on the iPhone (fixed 29 Dec).
- **Ground detail:** zoom 14 tiles use the node graph of `GroundGraph`: ground colours times a repeating pattern chosen by a mask (grass, stones, rock by the side it faces), fading from 60 to 650 m. Texture rows count from the other end in node graphs than in `UnlitMaterial`.
- **Roads:** `RoadGraph` multiplies the picture of the road (asphalt 512 x 512) by chippings and cracks laid out by the place in the world, fading by 40 and 160 m; in rain it draws rings of drops up to 26 m away. Not for natural paths (transparent edges); no rings with the mirror test switch.
- **Fog on the ground:** per pixel in `GroundGraph` with the same rule as for things (`objectHaze`); zoom 12 is baked with it by the distance to the route.
- **Plants:** `PlantGraph` multiplies the palette colour by a pattern (leaves, needles or bark by the colour, laid on from the side the face looks at, both in the texture coordinate), fading from 60 to 330 m, and moves trees in the wind by the height above their foot. One material for each fog band; not with "lit surfaces". Restriction: bushes and clumps stand still.
- **Sky in water and wet roads (test, switch off by default):** `mirrorMaterial` sets the values of a `ShaderGraphMaterial` made from the USD text of `ReflectionGraph` (Kit): line of sight mirrored per pixel, looked up in the sky and cloud textures, Schlick share, noise ripples and puddles, fog as a value. Water has a haze kind of its own (`HazeKind.water`). Restriction: only the sky is in the mirror. **(device: frame rate, look)**
- **Lit surfaces (test, needs sun shadows):** `surfacesLit`; objects and walls get their real normals, no glow, roughness 0.8, specular 0.08 and the light of `skyLight` (`SkyLightMap`, a computed HDR picture of sky and land, since 31 Dec 2026). No clear gain over the shadow test in the simulator; with the feature normal maps the walls get a real one here (`WallRelief`).
- **Occlusion culling (test):** `OcclusionCullingComponent`, no gain in the simulator, also with a loaded chip (31 Dec). **(device)**

## 10. Sky and weather

- **Sky:** equirectangular 1024 x 384 texture baked on the CPU (`SkyBaker`): gradient by sun elevation, glow, sun disc about 1.3 degrees, and a picture of the clouds. Two domes: sky (radius 120 km) and clouds (119 km, own alpha texture) that turns at 0.0005 rad/s (0.0012 in a storm). The second bake doubles the sky bake time at a rebuild. **(device)**
- **Clouds** (`CloudDetail`, 30 Dec): a pattern of big shapes and round lobes on a flat layer overhead, cut off at a limit that follows the cover, shaded by the cloud towards the sun and above. Drawn for every pixel by the node graph `CloudGraph` (switch "Sharp clouds", on); the same rules on the CPU give the picture for the mirror in the water and the fallback: change both together. Restriction: one flat layer, no thin high clouds, the shape of a cloud does not change while it drifts.
- **Weather** (`WeatherChoice`): clear, few clouds (22 %), partly cloudy (50 %, default), overcast, fog, rain, sun and showers (60 %, with a rainbow), snowfall, thunderstorm; `SkyConditions` gives sun visibility, greyness and haze per ring.
- **Rain and snow:** no particle system; one tile 16 x 10 x 16 m with 650 streaks or 1,000 flakes, 12 entities (2 x 3 x 2 tiles) on a world grid around the camera, shifted by fall speed x time; about 31,000 triangles for rain, 48,000 for snow; road tint wet/white.
- **Thunderstorm:** a strike every about 14 s at 600 to 6,000 m from a seed (repeatable), flash of 2 to 4 flickers (sky texture swap, sun light, screen veil up to 50 %), a jagged bolt ribbon from 1.9 km, thunder after distance / 343 s synthesised as mono samples, rain loop; sound follows Me > Workout sounds. Restrictions: mono thunder (no direction), every strike has bolt and thunder, no effect on fog and clouds, no snow settling.
- **Night:** stars and a full moon at made-up places, opaque between the two sky domes; windows and lamp glass are palette colours that glow by the height of the sun; pools of lamp light are see-through surfaces, nothing is really lit.
- **Pieces built on coarse heights** are built again when tiles have arrived (`tilesArrived`), not when their number differs.
- **On the water:** glitter and foam are one see-through layer over the water, independent of the mirror switch; mountains do not shade it, rivers have no foam.
- Not done: a smooth fog gradient inside a band.

## 11. Map objects (everything the detail query brings)

All objects come from the **same Overpass query** (no new outside service). Reach is measured from the route. Everything in this section is **(device)**.

| Object | OSM source | Reach | Builder | Main restrictions |
|---|---|---|---|---|
| Houses | `building`; `height`, `building:levels`, `roof:*`, `building:colour/material` | 250 m | `BuildingMesh`, `WallTexture` | Max 1,500 per window, outlines reduced to 40 points; none within 4 m of the route; storeys guessed from the position when untagged (under 60 m² one, else 20/50/30 % for 1/2/3); gable roofs with overhangs for at most 16 corners; no roof textures |
| Windows, doors, trim | generated | | `BuildingMesh` | At most 40 windows per house; 10 triangles per window; doors from 2.4 m walls; shutters on every other house under 9 m |
| Balconies, dormers | generated, homes only (28 Dec) | | `HouseDetail` | Balcony on the longest wall that does not look north, with 2.5 m of air in front; dormers only on gabled roofs at least 3.4 m wide per side |
| Churches | area from 60 m² | | `BuildingMesh` | Square tower with spire at one end |
| Streets, paths | `highway` (width by class: motorway 10 m ... paths 1.6 m) | 300 m (+280 m for far classes) | `StreetMesh` | Flat ribbons 0.35 m above terrain, 6 m pieces; left out where they run along the route (angle under 37 degrees, closer than 9 m); ends snap onto the route within 12 m |
| Stairs | `highway=steps`; `surface`, `step_count`, `width`, `handrail*` | 120 m | `StairMesh` | Rise from the terrain; none indoors, in tunnels or underground; on the ride's own way only where that is a path **(simulator)** |
| Junctions, roundabouts | shared nodes (three or more arms), `junction=roundabout/circular` | | `JunctionMesh`, `StreetMesh` | Patch 0.38 m above ground; rounded corners only for gaps of 50 to 160 degrees; stop line and zebra from 5 m width; roundabout 4 to 60 m radius, island with grass; patches are straight, they do not follow a curved road; no mini roundabouts |
| Pavements (other streets) | `sidewalk` tags | as the streets | `StreetMesh` | 1.8 m flat strip, no kerb, may overlap at junctions |
| Other roads in the distance | usual classes | 1.5 km | `StreetMesh(minimumDistance: 285)` | 12 m pieces, heights only from the finest terrain, built as far as heights exist; no bridges, junction shapes or markings |
| Railways, platforms | `railway=...` | 300 m | `StreetMesh` | Ballast ribbon with two rails; left out within 5 m of the ride's road except at crossings |
| Railway bridges, tunnels | `bridge`, `tunnel` on railways | | `StreetMesh.railBridge`, `railPortals` | Bridge 6 to 800 m as a level deck; tunnel as two portals; the ride's road under a railway bridge is not levelled |
| Level crossings | route crosses a railway (not along it, merged within 12 m) | at the route | `LevelCrossingMesh` | Plank deck, rails, two crossbucks; no barriers, no bells, only the ride's road |
| Road bridges | `bridge` on highways | 300 m | `BridgeMesh` | 6 to 800 m, 5 m pieces, slab, parapets 0.84 m, piers; no arches, ramps, no river bed |
| Tunnels | `tunnel=yes` | 3 km search | `TunnelMesh` | Culverts ignored |
| Fences, hedges, walls | `barrier=...` ways | 60 m | `BarrierMesh` | 3 m pieces, none on the ride's road; pieces without terrain height skipped |
| Traffic signs | `traffic_sign`, `highway=stop/give_way` | 60 m | `TrafficSignMesh` | Speed limits 5 to 130, stop, give way, priority road, town sign (German codes and `AT:53.17a`, `AT:52.10a`); the Austrian priority-road sign is not read; 3 x 5 pixel font |
| Guidepost texts, direction boards, town names | `direction_*` on guideposts, `destination*` on ways, `name` on town signs | 30 m, boards at junctions of the route | `DirectionSigns`, app `SignPainter` | Mapped text only, four lines a plate; no fog on the lettering; no `destination_sign` relations **(simulator)** |
| Street furniture | lamp, bench, bus stop, signals, picnic table, shelter, fountain, bollard, gate, guidepost, info board, waste basket, bicycle rack | 60 m | `FurnitureMesh` | At least 3 m from the route, facing the road; lamps only from the map; lift gates drawn open |
| Landmarks | crosses, shrines (60 m); towers, masts, chimneys, water towers, wind turbines, lighthouses, windmills (900 m) | | `LandmarkMesh` | Not within 6 m of the road; blades of turbines and windmills turn (`Rotor`: own entity at the hub, `updateRotors` each frame, 9 to 16 turns a minute) **(device)** |
| Power lines, lifts | `power=line/minor_line`, `aerialway` | 300 / 900 m | `WireMesh` | Pole at every point, cables sag 2 % of the span, poles off the road; cabins every 70 m (5 m/s), chairs every 28 m (2.5 m/s), at most 60 per lift, moving on a closed loop since 28 Dec (`LiftLine`, one entity each); a big cable car looks like a gondola |
| Cliffs, single rocks | `natural=cliff`, `natural=rock/stone` | 300 / 60 m | `CliffMesh` | Rock face on the drop side, 3.5 to 6.5 m deep, none within 5 m of the road |
| Vineyards, orchards | `landuse=vineyard/orchard` | 300 m (rows within 150 m) | `CropMesh`, `VineMesh`, `GreeneryTexture` | Rows along the longest side, 5 m clear of the road; leaves on stems and posts, bare in winter; caps 2,500 row points and 250 trees per piece (in the order of the map, so orchards can be missing, open). Leaves come from one baked picture in the path of the walls, not from the dearer `PlantGraph` |
| Piers | `man_made=pier` | 300 m | `PierMesh` | Level deck 0.4 m above the shore end, posts, rails; closed ways ignored; at most 60 per piece |
| Water | `natural=water`, `waterway` | 4 km window | `WaterMesh` | See 11.1 |
| Kilometre signs | generated | at the route | `KilometreSign` | See section 8 |
| Finish gate | generated at the end of the route | at the route | `FinishGate` | See section 8 |

### 11.1 Water in detail

- **Flat lake:** shore heights differ by at most 3 m, or the terrain inside the outline is flat (20 x 20 grid, middle half of the points within 3 m, median level); surface at the lower quarter of the shore heights + 0.25 m. An outline with terrain much higher or lower inside (within 8 m) is not a lake: it is draped. A wide river (long outline) is draped too, but with its outline kept to 3 m and on the level of `RiverLevel`, so bumps and low banks of the elevation data do not show; it does not count as a lake (no mirror, boats, reeds).
- **Draped (rivers, reservoirs, slopes):** triangles cut across their longest edge to 25 m (12 m near houses), each corner 0.35 m above the terrain; **triangles on terrain steeper than 0.35 m/m (19 degrees) are left out**.
- **Rivers and streams** (`StreamMesh`, 29 Dec): ribbons 1.2 to 8 m wide that follow the ground, one mesh per window; stretches in a pipe are not drawn and get a stone mouth at both ends; under the ride's road or track the water always runs through a pipe, a natural path up to 2 m wide is waded, bridges stay as they are; white water on slopes over 0.5. The water runs (`StreamTexture`, one moving texture offset, faster where it is steep; ice in winter).
- **Big lakes:** more than 300 outline points: filled by `addRows` from the full outline, 3 m horizontal strips (at most 1,500 rows), clipped to the window plus 800 m, even-odd spans so islands stay out; diagonal shores become trapezoids (smooth shore); level from the shore points near the drawn part.
- **Snow on the way:** trodden snow on paths and gravel roads above the snow line (`SceneryRules.isSnowy`), asphalt is cleared; stones show through it with 15 % (`RoadDetail.throughSnow`, 1 Jan 2027).
- **A road the course passes twice** is drawn once, by the earliest pass whose chunk is loaded (1 Jan 2027, `earlierPass`, `chunkUsesRoad`).
- **Streets** lie on the ground across their width (parts of 2 m where it is more than 10 cm off the straight line, 1 Jan 2027).
- **Plants, rocks and herds** do not stand on other streets, tracks, railways or in houses (1 Jan 2027, `GrassMesh.Obstacles` in `SceneryChunk.build`).
- **Houses are cut out** of lake surfaces (3 m margin), river pieces and draped triangles, so a house never has water at its wall; the window is built again when one more detail piece arrives.
- **Guards:** engulfing outlines dropped (120 m of route), triangles outside the outline left out (self-crossing rings), inner rings kept as holes in the land cover (the mesh of a small ear-clipped lake still ignores holes).
- Restrictions: lake bed colour comes from 20 m cells (shore cells in 2.5 m parts) and ends one pixel (6.5 m) inside the shore (`GroundBaker.isBank`, 1 Jan 2027); the shore steps by 3 m in the rows; the elevation data under a lake may show the water surface, so the real shore can differ.

## 12. Figures and cameras

- **Cyclist** (`RiderMesh`, about 8,000 triangles per pose, 12 leg poses swapped by cadence; wheels spin with the speed; tilt with the slope and lean into bends by `RiderMotion`) and **runner** (`RunnerMesh`, about 5,500 triangles, 12 stride poses; one stride = two steps). Both are lofted from elliptical cross-sections with a normal at every vertex (`FigureParts`: `addLoft`, `addLimb`, `addCapsule`, `addEllipsoid`, `addRing`; `HumanParts`: leg, shoe, torso, arm, hand, neck, head).
- **Camera modes** (`CameraMode`): chase, far chase, handlebar (first person). The first-person parts (`CockpitMesh`: drop bars, hoods, computer, gloved hands, forearms; for running swinging arms and a watch at eye height 1.62 m) hang as children of the camera; near plane 0.1 m in this view, 0.3 m otherwise. Running: camera 25 % closer, 10 km/h, 170 steps/min default.
- **Right-hand lane** (29 Dec): rider, camera and look-at point ride in the middle of the right lane on roads and in the middle of paths (`RouteSurfaces.ridingOffset`, change within 20 m on both sides; `laneHeight` keeps the wheels on the ribbon). Always on. Right-hand traffic only.
- **Map details on coarse heights** (29 Dec): a detail piece that had to use coarse terrain heights is shown, counts as unfinished and is built again when more tiles are in.
- Restrictions: no face, no cloth folds, no standing on the pedals, no second skin tone, no footprints.
- **Sound and dust of the ride** (28 Dec): `GroundContact` (surface + snow + rain) picks the synthesised tyre loop or footstep (`RideSound`), `RideSoundMix` the volumes, `Footfall` the moment a foot lands (from the pose phase), `GroundPuffs` dust, spray or snow behind the wheel and under the shoes (at most 40 discs that face the camera, 16 opacity steps per kind). Decisions: synthesised instead of recorded (no licences, no files); one owner of the audio engine (`LiveSound`); the snow rule is shared with the road texture (`SceneryRules.isSnowy`). Restrictions: no echo in tunnels, no camera shake, no puddles **(device)**

## 13. Frame budget, threading and consistency

- **Builds** run in detached tasks: `.userInitiated` for terrain meshing and route chunks, `.utility` for map parsing and painting, water, detail meshes, far roads and thunder synthesis; results come back through `enqueue(label)` and are applied on the main thread by `runPendingWork` for **about 4 ms per frame**. RealityKit meshes are made before that, in `MeshShaper.make` (`MeshResource(from:) async` works off the main thread; `MeshResource.generate` does not). Pictures and meshes of things are prepared the same way before their first use (`prepare`, `prepareThings`, 31 Dec); do not call `MeshResource.generate` or make a texture on the main thread while riding. The longest job is now 3 to 5 ms in the simulator (once 16); each job has a label; number, mean and longest of each kind and the late frames are in the report. Fine terrain tiles are not cut into squares: the measurement against it (31 Dec) was worthless, but the ground costs only 0.3 to 0.8 ms in all (`Plans/engine-review.md`).
- **Generations and serials:** every asynchronous result carries the generation (course) or serial it started with and is dropped when the world has moved on (`finishWater`, `finishDetail`, `finishChunk` ...).
- **Removal:** terrain tiles and road chunks go when they leave their range; detail pieces and water windows (28 Dec) when they are outside the build range and their stretch of the route is more than 1,500 m (water 4,000 m) from the rider (`SceneryDetail.passes`). Their parsed map data stays in memory for the way back.
- **Invalidation:** when a detail piece arrives, the road chunks and the detail and water meshes of that area are built again (`invalidate(window:)`); fine terrain tiles of a land window that has arrived are marked stale and stay drawn until their new version is ready (`staleTerrain`).
- **Audio:** `AVAudioSession.setActive` is called on a serial queue (`AudioSessionControl`) because it blocks.
- **Main actor:** `PlaygroundScene` is `@MainActor`; the Kit has no actors.

## 14. Settings

**Screen stays on:** `PlaygroundView` sets `isIdleTimerDisabled` while it is on screen and restores the previous value when it goes away (no setting).

`PlaygroundModel.Settings` (not stored between launches): season (auto or forced), time of day (golden hour default, custom hour), weather, road surface (fallback when the map has none), near grid step (1 = fine, default), plant density (0.1 to 1), dense grass (on), ground detail (on), leaves and wind in the trees (on), sharp clouds (on), road from close by (on), falling leaves (on), glitter and foam on water (on), smoke from chimneys (on), birds (on), mist in the valleys in the morning (on), settling snow (on), shadows of clouds (on), rainbow (on), aircraft (on), balloons (on), reeds (on), boats (on), moving cows and sheep (on), butterflies and fireflies (on), glow on mountains (on), shooting stars (on), breath in the cold (on), wake of boats (on), oncoming cars (on), trains and barriers (on), hikers (on), marmots and chamois (on), glare of the sun (on), paragliders (on), reeds in the wind (on), oncoming cyclists (on), spray behind cars (on), drifting snow (on), whirling leaves (on), swans and ducks (on), roe deer (on), path of the moon on water (on), snow and cracks on frozen lakes (on), motorcycles (on), tractors (on), people at the finish (on), rings of rain and fish on lakes (on), ring around the sun and the moon (on), warning lights on masts (on), glow around lamps in fog (on), bats (on), seeds over the meadows (on), moths around the lamps (on), turning wheels of cars, motorcycles and tractors (on), glints on snow (on), icicles (on), snow sliding off trees (on), water in the fountains (on), sprinklers (on), laundry (on), scarecrows (on), dogs of the hikers (on), herons (on; they keep their state when their lake is built again: `Herons.after`), cats, chickens, parasols, televisions, lights along the eaves (`villageGroup`, all on), night-shining clouds, shadow of the earth, lens clouds, satellites, sheet lightning (`skyGroup`, all on), beehives, raised hides, log piles, water lilies, paddlers (`landGroup`, all on), snow poles, reflectors, snow plough, timber lorry, coach, parked cars (`roadGroup`, all on), eagle, swallows, crows, fox, hare (`animalGroup`, all on), flags at the finish (on), lights of aircraft (on), burner flames (on), light of cars on the road (on), stars, moon and lamps (on), `flipV` (default on, test switch). Outside `Settings`: speed, cadence, camera mode, sport, play/pause, side map on/off, cache size limit, "Clear tile and map cache". **Always on, no switch:** land cover, glaciers, water, other roads, road surface from the map, download in advance, map turning with the direction of travel.

## 15. Measurement

Overlay and "Copy report": fps (average, 1 % low, worst second), memory (now and peak), thermal state (now and worst), triangles, tiles, data downloaded, seconds waited for terrain, jobs run and queued, slowest job, road chunks built and failed tries, cache status, windows and detail pieces separately. The decision for the engine question is the 30-minute Release run on the iPhone 15 (open).

## 16. Testing

- All Kit logic is covered by Swift Testing in `Tests/ErgoLabKitTests/` (`LiveViewTests.swift`, about 275 tests in 37 suites for the live view; 569 tests in the whole package, all passing on 20 Dec).
- Tests check geometry (triangle counts, positions on the right side of the road, normals pointing out), parsers (JSON snippets of Overpass answers), rules (probabilities, shares, levels), cache policy and the query text.
- Not covered by any test: anything that needs RealityKit or a device (materials, haze bands, cloud alpha, work queue timing, audio, frame rate). That is why every object is **(device)** until a screenshot shows it.
- Workflow (`CLAUDE.md`): `xcodegen generate`, build, run the tests, update `ARCHITECTURE.md` + copy, the progress log and, when needed, the plan, in the same commit; push at once and check that the CI run is green.

## 17. Restrictions and known limits (all in one place)

**Data:** public servers for light use; patchy OSM worldwide (fallback rules from altitude and slope); the Austrian priority-road sign and the end-of-town sign are not read; elevation under lakes and rivers may show the water surface.
**Accuracy:** objects are exact only where the fine terrain (zoom 14) is drawn; a route from a routing service can lie up to 12 m beside the mapped road (offsets over 12 m are not corrected); junction patches are straight; ground colour is 20 m coarse; lake shores step by 3 m.
**Look:** ground, roads and figures keep unlit colours (light of the sky on walls and plants, shadows from objects, and sky and land in the water come with the render features, on from the start); flat roofs, dormers and towers without texture; one lane in each direction, whatever the map says (lane arrows show the lane the ride takes); only wind turbine blades, windmill sails, lift cabins and chairs, clouds, running water, the dense grass, the trees, animals, boats, cars, trains, barriers and hikers move; no level of detail for houses and map objects; no frame cap.
**Weather:** mono thunder, rain rings only on roads and lakes, fresh snow settles in eight steps but does not melt, leaves out flowers and lakes and whitens the road in tunnels, the shadows of clouds fit only the number of clouds and leave out houses, water, animals and the rider, wind only in grass and trees (not from the map or a real forecast); stars, Milky Way and moon are not the real ones, single trees and houses do not cover the glare of the sun, lamps and the bike light brighten only the ground; cows, sheep and bales stand at made-up places on mapped meadows and fields (the animals move only near the rider and do not avoid each other), reeds and boats are made up too, as are marmots and chamois, which do not walk, butterflies and fireflies are drawn far larger than real ones.
**Lakes:** one level for all map windows (`LakeKey`, `lakeLevels`); measured on the finest ground only, not taken over when it is 0.6 m or more off. The first fine measurement counts, so the level depends on where the ride starts (Wörthersee 440.62 or 440.93 m; both looked at, no flooding).
- **Light on the road** (cars by day: only of cars that are in a tunnel) is painted, 14 cm above the road (lower it disappears under the patches of joining streets); it lights nothing that stands.
- **Graphics times in this document** taken from the live view report prove nothing (the chip lowers its clock when there is little to do); reliable ones are in `Plans/engine-review.md` and come from the button "Measure the load of the graphics chip" (1 Jan 2027).
- **Cost of all life in the landscape** (cars, cyclists, birds, animals, hikers, boats, aircraft; simulator on a Mac, 30 Dec 2026): about 0.1 ms of processor time a frame; graphics time 6.3 to 7.6 ms with and 6.4 to 7.2 ms without, within the scatter. By night (Grossglockner km 6; only one sample had a lit car): 6.6 to 7.5 ms with, 6.8 to 7.2 ms without. At the finish with 116 people: 6.8 to 6.9 ms with, 6.7 to 7.0 ms without. Fog at night with street lamps (Grossglockner km 0.8): 7.0 to 7.2 ms with and without the small life and lights of 30 Dec, evening; rain at the Wörthersee with 900 places of rings: 7.1 to 7.2 ms with, 7.6 ms without. Nothing is measured on a device.
- **Traffic:** cars, cyclists, motorcycles and tractors only come towards the rider, nobody overtakes, one slow vehicle at a time, they are not on other streets, and do not know one-way roads; every level crossing on a road gets barriers; a rider who becomes more than one and a half times as fast could still meet a train; hikers walk only towards the rider and do not avoid trees; no sound for any of them **(device)**.
**Platform:** RealityKit's texture origin and the opacity of the clouds are unverified (device); settings are not stored between launches.
**Release:** a wide release needs an own map extract or tile server; the App Store privacy answers and description must mention the network use; credits are built (Me > Credits and licences); open points are in `Plans/release-rights-review.md`.

## 18. Open and next

1. Look at every **(device)** item on a device (tunnels, bridges and rider height, level crossings, piers, lifts, signs, furniture, pavements, shore houses).
2. Release build on the iPhone 15 for 30 minutes on the Grossglockner course, then "Copy report" (decides the engine question).
3. Decide `flipV` after comparing the ground textures with it on and off.
4. Judge the test switches on the device: sun shadows, lit surfaces, picture effects, sky in water and wet roads, skip hidden things. (Frame cap: no public setting in `RealityView`; instancing: measured, only worth it with denser forests.)
5. Then, in the order of the plan: the Austrian priority-road sign (none of the five courses in the simulator's cache has one in the map), scenery lab screen, the HUD.
