# ErgoLab live view: a rendered landscape for GPS courses (plan, spike far advanced)

Status: version 7, 20 Dec 2026 (afternoon). Option C (own renderer, RealityKit) is chosen and stays (engine study of 18 Dec, checked again on 31 Dec in `Plans/engine-review.md`: no change unless a tripwire is hit). The phase 0 spike has grown into a large part of phases 2, 3 and 5: the Playground tab (section 9.2) renders terrain, road, OpenStreetMap land cover, water, houses, bridges, streets, trees, a cyclist and a runner. The technical detail of everything built is in `ARCHITECTURE.md` section 9.2 (copy: `Plans/ergolab-architecture.md`); what was done when, and what is open, is in `Plans/live-view-progress.md`. Facts about outside services were read on 17 Dec 2026; where a page could not be read, this is said. Numbers marked "to tune" are my starting guesses, not sourced facts.

## 0. Decisions so far

| # | Decision (Christian, 17 Dec 2026) | Consequence in this plan |
|---|---|---|
| 1 | Option C: own real-time renderer | Sections 4 to 6 |
| 2 | Minimum device: iPhone 15 (A16, 6 GB RAM) | Section 7 |
| 3 | Rider figure: a simple stylised figure | Section 4.4 |
| 4 | Scenery generated on the fly, not prepared in advance | Section 5 |
| 5 | Scope is scenery only: road, off-road, mountains, hiking on grassland, rocks, woods, mountain road, city | Section 4.6 |
| 6 | Procedural ground is fine (aerial photos not required) | Section 3 |
| 7 | The app is not sold, perhaps given away as a free app | Section 3 (licences), section 10 |
| 8 | Worldwide from the start | Section 4.6 (biomes), section 5 |
| 9 | Look: stylised like common indoor-cycling games, with several render styles | Section 1.1, section 4.5 |
| 10 | No multiplayer | Section 8: nothing networked, no other riders |
| 11 | Scenery must consider the seasons | Section 4.7 |
| 12 | Many more scenery modes, especially for running (many different undergrounds) | Section 4.6 |
| 13 | Spike course: the built-in Grossglockner High Alpine Road | Section 9.1 |
| 14 | Four reference pictures supplied (three views of a commercial indoor-cycling game, one real mountain-road photo; not in the repository) | Section 1.2 |
| 15 | Running priorities: mountain, woods, rock roads | Phase 3 order in section 9 |
| 16 | Season from the current date, with a setting to force a season | Section 4.7 |

Still open: section 11.

## 1. What is being asked

During a course ride or run (courses have GPS coordinates), show a cinematic, rendered view of the landscape at the rider's current position, moving with the rider's real speed. Cycling and running must look different. Several render styles, chosen by the rider.

**What the first sample shows.** The X link itself could not be opened (the site blocks automated access), so this plan used the two screenshots only: a first-person handlebar view in a village, and a chase view of an orange-jersey rider in a forest, with a HUD for distance, time, speed and power. Both have **hand-authored** scenery.

### 1.1 Look target: stylised

Stylised means a **clean, slightly stylised, saturated world** with simplified textures, soft lighting, a very readable road, and a rider figure that is clearly a figure, not a photo. That is good news:
- It is **easier to reach** by generation than photo realism. Simplified shapes, flat-ish colours and soft light hide the lack of hand-made detail, and they cost less GPU time, which helps on an iPhone 15 over an hour of riding.
- It fits the multi-style idea: the default style is "stylised", and other styles change materials, colours, sky and post-effects on the same scene.
- It changes the earlier plan: the **default style is now "Stylised"** (not photoreal), and a photo-based "Natural" style becomes an optional later pack.

Legal note: take the *general approach* only. Do not copy the worlds, rider models, road or UI look of any existing game, and do not use other products' names in the app or the store listing.

### 1.2 What the four reference pictures tell us

| Picture | What it shows | What we take |
|---|---|---|
| 1. Game, cycling on a mountain road at sunset | Wide dark road with double centre line and edge lines, saturated grass with pink flowers, layered stylised mountains with warm haze, painterly sky, chase camera behind and above the rider | The core look recipe below |
| 2. Game, cold fjord valley | More realistic rock faces with snow patches, bare brown shrubs, a lake in the valley, dusk blue light, narrow road with cracks | Snow patches on rock at altitude (fits the season shader), bare scrub in cold biomes, water, cool light |
| 3. Real photograph, hairpin in forested mountains | Guard rails, white markings around the hairpin, conifer forest, ridges in golden light | Mood and lighting target; hairpin geometry with rails; target for the later "Natural" style. Brand logos on bike and kit must not be copied |
| 4. Game, running on a rocky track | Pinkish-tan gravel track with light edges, big layered rock wall, boulders, bright grass with yellow flowers, conifers, chase camera behind the runner | Running surface palette, rock strata on cliffs, grass and flower detail, boulders next to the path |

**Look recipe distilled from these (the "Stylised" default):**
1. **The road is the hero**: wide, dark, fine crack texture, clear lines *(built 30 Dec: `RoadDetail`)*; width from the real road. Marking style follows the country of the course (white dashed centre line in Austria; double yellow where that is the local style).
2. **Layered mountains in the distance**: coarse far terrain out to many kilometres, three or four haze bands (atmospheric perspective), warm light on one side, cool shade on the other. Cheap, because far terrain is coarse.
3. **Grass that reads as grass**: saturated, chunky blade cards, densest next to the road, sprinkled with flowers. *(Built 29 Dec: `GrassMesh`, blades in the colour of the ground, moving in the wind.)*
4. **Rock with character**: large faceted slabs with visible layering, a slope-driven rock material on steep ground, boulders near the path. *(Built 29 Dec: `GroundDetail`; the large faceted slabs themselves are not.)*
5. **Slightly stylised conifers** with layered skirts; bare scrub in cold areas; snow patches on rock by altitude and slope.
6. **Light does the work**: low sun, warm rim light, long soft shadows, haze, gradient sky with a few soft clouds. *(Clouds with crisp edges, bright tops and grey undersides since 30 Dec: `CloudDetail`.)*
7. **Chase camera** about 2 to 3 m behind and above, figure in the lower third, the road ahead curving into the view (matches 4.3).
8. **Figure**: Our code-built figure should still have tapered limbs, helmet, shoes, shorts and jersey with a stripe, so it reads as a person; it will be simpler than the references.

## 2. Where the pictures can come from (options)

| # | Approach | Verdict |
|---|---|---|
| A | **MapKit 3D** flyover: cheap, no ground-level scene, no figure, no styles | Optional "fly-over" mode and fallback only |
| B | **Google Photorealistic 3D Tiles**: policy page could not be read; terms probably forbid restyling; key and billing | Not recommended |
| C | **Own real-time renderer** (RealityKit or Metal) | **Chosen** |
| D | Generated video | Not suitable (not live, not tied to the route) |

## 3. Data stack (worldwide)

The ground is **procedural**, built from land cover, surface and slope. No aerial photos are needed.

| Layer | Source | Notes and licence |
|---|---|---|
| Terrain height | **AWS Terrain Tiles** ("Terrarium", global, free) | Roughly 5 to 10 m detail at our latitude; attribution needed. Better regional models (Austrian laser scans and similar) possible later |
| Roads, paths, surfaces | OpenStreetMap: `highway`, `surface`, `smoothness`, `tracktype`, `sac_scale`, `trail_visibility`, `mtb:scale`, `lit`, `bridge`, `tunnel`, `highway=steps` | ODbL, attribution. Global |
| Land cover and nature | OpenStreetMap: `landuse`, `natural`, `leisure`, `wetland`, `water`, and for woods `leaf_type`, `leaf_cycle`, `species`, `genus` where mapped | Patchy detail, so rules and climate fall back for the gaps |
| Buildings | OpenStreetMap: `building`, `building:levels`, `height`, `roof:shape`, `building:colour` | Footprints are good in cities, heights patchy; fallback rules in 4.6 |
| Climate and biome | Latitude, altitude, hemisphere, OSM tags (`natural=desert`, `sand`, `tundra`, ...), optional per-course override | No dataset download needed for the first version (see 4.6) |
| Season and snow | Date plus place (and later optionally real weather and snow depth from a weather service, to verify) | 4.7 |
| Sun and sky | Computed from place, date and time | No data needed |
| Ground photo (optional, later) | basemap.at (Austria) or similar | Only for an optional "Natural" style; licence **unverified**, check first |

**Free app, not sold.** This removes the sales-licence risk, but the attribution duties for OpenStreetMap (ODbL) and the terrain tiles stay (credits screen and in-view credit). The bigger point with a public free app is **load on shared services**: many users would hit the public Overpass servers. That is fine for one person, not for a crowd. If the app is released widely, OSM data must come from a source we control (regional extracts or vector tiles on a small server), which costs money and operations. This is a later decision; the code keeps the source behind a small interface so it can be switched.

## 4. The renderer

### 4.1 Technology
- **RealityKit** (`RealityView`) first: PBR materials, instancing, lights, post-process hook, no engine dependency.
- **Metal** directly only if the spike shows RealityKit cannot hold the frame rate. The scene description stays independent of the engine.
- No Unity or Unreal.

### 4.2 Scene model
Built around the existing **course track** (`CourseTrack`: distance, coordinate, height at any metre):
1. **Camera rig** (pure maths, unit tested): position and heading from distance covered, look-ahead, smoothing, per sport and camera mode.
2. **Terrain**: rings of levels of detail (fine near, coarse far), built as the rider moves; skirts and fog hide borders.
3. **Path ribbon**: the route line as a strip draped on the terrain; material, width, edges and wear from the **surface** (4.6).
4. **Scenery generator**: labels stretches of the route, scatters trees, rocks, buildings and details by rules, instanced.
5. **Sky, light, season, weather**: procedural sky, sun from place and date, haze, soft shadows, seasonal colours and snow (4.7).
6. **Rider figure** (4.4).
7. **HUD**: SwiftUI on top.

### 4.3 Cycling and running look different
| | Cycling | Running |
|---|---|---|
| Camera | Handlebar view (first person) and chase view (about 3 m behind, 1.8 m up) | Chase view (about 2.5 m behind, 1.6 m up) and a close "runner's eye" view |
| Feel | Wider field of view; fast flow of trackside objects; lean in bends | Narrower, calmer; more detail at the feet; gentle head bob |
| Ground | Roads and cycle paths first, wider ribbon, markings | **Every kind of underground matters** (4.6): paths, trails, stairs, sand, snow |
| Figure | Rider on bike; pedals follow cadence | Runner; stride follows speed, arms swing, body bounces on each step |
| Contact effects | Tyre noise and slight shake on rough ground | Footprints, dust, splashes, snow puffs, footstep sound by surface |

### 4.4 The rider figure (simple, stylised)
- Built **in code** from simple shapes (capsules, spheres, tubes, wheels as tori) as a joint hierarchy rotated each frame: no 3D artist, no model licence, tiny memory.
- Cycling: legs follow cadence, wheels spin with speed, torso leans with power. Running: stride from speed, arm swing, bounce.
- Jersey and bike colour are settings. Styles swap materials and proportions later.
- Sits behind a small interface (`RiderFigure`: cadence, speed, lean, colour), so a modelled USDZ figure can replace it later.
- It will look like a clean game mannequin, which fits the stylised look target.

### 4.5 Style packs (designed in now, one shipped first)
`SceneStyle` = palette and colour grading, sky model, light and fog, ground and surface materials, vegetation set, figure materials, post-effects, sounds. Data plus a few shaders; the scene builder never contains style code.
- **Stylised** (default, first): simplified textures, saturated but natural colours, soft light, clear road.
- **Natural** (later, optional): PBR, finer detail, optional aerial photo ground where available.
- **Comic**: toon ramp lighting, outlines, reduced palette.
- **Space opera and fantasy**: only as *original* themes. Using the names, places or characters of existing films or books in the app or the store listing creates trademark and copyright problems.
- Style changes materials and look only; the same scene data (surface, setting, biome, season) drives all of them.

### 4.6 Scenery: four layers that combine

Listing every combination by hand would not work (about 25 surfaces times 20 settings times 8 biomes times 4 seasons). So the scenery is **composed from four independent layers**, each chosen by rules, each with its own small kit:

1. **Surface** (what you ride or run on): decides the ribbon material, width, edges, camera shake, contact effects and sound.
2. **Setting** (what is around the route): decides the large objects and the mood.
3. **Biome** (the climate zone): decides which plants, which colours, which sky.
4. **Season** (4.7): modifies colours, plants, snow, light.

The generator labels the route in stretches of about 100 m, picks one value per layer, and blends neighbours over about 100 m. All four labels are pure logic in ErgoLabKit, unit tested with sample routes.

#### Layer 1: surfaces

OSM `surface`, `highway`, `tracktype`, `smoothness`, `sac_scale` and a few other tags map to a surface; unknown values fall back by `highway` type and setting.

| Surface | Sport | Typical OSM signals | Look and effects |
|---|---|---|---|
| Smooth asphalt road | both | `asphalt`, `highway` road types | Dark asphalt, centre and edge lines, subtle tyre noise |
| Rough or patched asphalt | both | `smoothness=bad`, old roads | Cracks, patches, grit at the edges, camera shake on the bike |
| Concrete road or slab path | both | `concrete`, `concrete:plates` | Light grey, expansion joints, rhythmic "ticking" sound on the bike |
| Cycle lane or cycle path | both | `highway=cycleway` | Coloured or marked strip, bicycle symbol |
| Pavement and sidewalk | run | `highway=footway`, `footway=sidewalk` | Grey slabs, kerbs, drain covers |
| Paving stones | both | `paving_stones` | Rectangular stone pattern |
| Cobblestone and setts | both | `sett`, `cobblestone` | Bumpy stones, strong shake on the bike, short sharp footsteps |
| Tartan running track | run | `leisure=track`, `surface=tartan` or `artificial` | Red or blue track, white lane lines, stadium setting |
| Artificial or sports grass | run | `artificial_turf` | Bright green turf, pitch lines |
| Compacted or fine gravel path | both | `compacted`, `fine_gravel`, park paths | Light beige, firm, soft crunch |
| Loose gravel and pebbles | both | `gravel`, `pebblestone`, rough tracks | Visible stones, dust puffs, loud crunch, shake |
| Forest road | both | `highway=track`, `tracktype=grade2/3` | Light dirt with grass strip, ruts |
| Dirt and earth trail | both | `dirt`, `earth`, `ground` | Brown, packed, dust when dry |
| Single-track with roots | run (mtb) | `highway=path`, `mtb:scale`, woods | Narrow, roots across the path, leaf litter, bumpy |
| Pine-needle and leaf carpet | run | Conifer or deciduous woods, autumn | Soft covering on the path, muffled steps, leaves puff up |
| Muddy and wet trail | run | `mud`, wetland edges, rainy weather | Dark glossy ground, puddles, splashes, slower stride look |
| Grass meadow path | run | `grass`, `natural=grassland` | Worn strip in the grass, grass tufts at the sides |
| Mown or open grass | run | `leisure=park`, `landuse=meadow` | Short grass, no clear path |
| Wooden boardwalk and planks | run | `wood`, `highway=footway` with `bridge=boardwalk` | Plank texture, hollow thud, rails |
| Stairs | run | `highway=steps` | Real steps, stride and camera rise in steps, handrail |
| Rock slab | run | `surface=rock`, bare rock | Grey stone, scratches, grippy sound |
| Rocky trail and stone steps | run | `sac_scale=mountain_hiking` and harder | Stones of mixed sizes set in the path, high step motion |
| Scree and talus | run | `natural=scree`, `scree` surface | Loose small stones, slides and clatter, dust |
| Sand (beach and dune) | run | `sand`, `natural=beach` | Pale sand, footprints, soft low sound, slower motion cue |
| Snow, packed snow, ice | both | winter season at altitude or latitude; `snow`, `ice` | White ground, footprints, snow puffs, blue shadows; slippery sound |
| River shingle and shore | run | `natural=shingle`, riverbank | Round stones, water close by |
| Bridge deck | both | `bridge=yes` | Deck with rails, hollow sound, view down |
| Tunnel and underpass | both | `tunnel=yes`, `highway` with `tunnel` | Road levelled through the hill, dark walls, roof, lamps, portal frames (built 20 Dec); light dimmed inside (built 20 Dec); echo still open |
| Towpath and promenade | both | `waterway` or `natural=water` edge, `highway=footway` | Smooth path beside the water, benches, railings |
| Plaza and pedestrian zone | run | `highway=pedestrian`, `place=square` | Paved area, fountains, street furniture |

The running-specific surfaces (about 20 of the 28) are what makes running different from cycling here. Cycling uses mostly the first 12, plus gravel, dirt, snow, bridge and tunnel.

#### Layer 2: settings

| Setting | Signals | What is generated |
|---|---|---|
| Countryside road | Road, farmland, few buildings | Fields, hedges, fences, poles, scattered trees, farm houses |
| Farmland and vineyards | `landuse=farmland`, `vineyard`, `orchard` | Crop rows, vine rows on slopes, orchard trees in lines, field tracks |
| Village | A few buildings per 100 m, `place=village` | Small houses with pitched roofs, gardens, fences, church tower |
| Town and city | Dense buildings, residential and commercial land use | Buildings from footprints with facade and roof materials, mid-rise blocks, **skyscrapers** (glass facade, lit windows at night), street trees, lamps, traffic lights, crossings |
| City park and green spaces | `leisure=park`, `garden` | Lawns, flowerbeds, benches, ponds, tree groups, paths |
| Riverside and lakeshore | `waterway`, `natural=water` close | Water with sky reflection, reeds, shore, bridges, boats later |
| Coast and beach | `natural=coastline`, `beach` | Sea, waves, dunes, beach grass, rocks, promenade |
| Woods | `landuse=forest`, `natural=wood` | Trees by biome and elevation, undergrowth, ferns, light shafts, dappled shadows, fallen logs |
| Heath, moor and wetland | `natural=heath`, `moor`, `wetland` | Low shrubs, heather, bog pools, reeds, duckboards |
| Mountain road | Strong climb, hairpins (heading change over about 120 degrees in 150 m), slope beside the road | Guard rails, retaining walls, rock cuts, snow poles, valley views |
| Alpine meadow and grass hike | Above the tree line (about 1,800 to 2,100 m in the Austrian Alps, to tune per region and latitude), `grassland` | Short grass, flowers, boulders, far peaks, thin haze |
| Rocky ridge and scree slope | Steep slope (above about 35 degrees), `scree`, `bare_rock` | Boulders and slabs by slope, drops with exposure, sharp light |
| Glacier and snowfield | High altitude, `natural=glacier` | White ground, crevasse hints, moraine stones, cold light |
| Desert and dunes | `natural=desert`, `sand`, arid biome | Sand and rock, sparse shrubs, heat haze, long views |
| Industrial and railway | `landuse=industrial`, `railway` | Warehouses, fences, container yards, rails (disused rail trails for runners) |
| Stadium and sports ground | `leisure=stadium`, `track`, `pitch` | Stands, floodlights, pitch lines |
| Cemetery, campus, plaza | `landuse=cemetery`, `amenity=university` | Trimmed lawns, paths, buildings; calm mood |

#### Layer 3: biomes (worldwide)

Chosen from latitude, altitude and hemisphere, corrected by OSM tags where mapped, and by an optional per-course override ("Auto", "Temperate", "Mediterranean", "Boreal", "Alpine", "Desert", "Tropical"). Built-in courses carry a biome hint; imported GPX files default to Auto.

| Biome | Plants and look (first kit) |
|---|---|
| Temperate (central Europe, most of the sample routes) | Spruce, fir, larch, beech, oak, birch; meadows; hedges |
| Alpine | Dwarf pine, larch at the tree line, alpine grass, flowers, lichen rocks |
| Mediterranean | Pines, cypress, olive, shrubs, dry grass, terraced hills, warm light |
| Boreal and tundra | Spruce, birch, low shrubs, lichen, lakes, long low light |
| Desert and semi-arid | Sparse shrubs, cacti or palms depending on region, rock, sand |
| Tropical | Palms, broadleaf trees, dense undergrowth, bright greens |

Trees, palms, shrubs, grass and rock variants are **generated in code** (trunk and crown from noise-shaped shapes, rocks from displaced icospheres), about 4 to 6 variants per plant type, with per-instance colour so the same mesh gives many looks (needed for seasons).

#### Generation rules (all layers)
- **Deterministic**: the random seed comes from the tile coordinates and the course, so a place always looks the same.
- Scatter by blue-noise sampling (even spacing, no clumps). Density comes from the setting and the quality preset.
- Buildings: footprint extruded to the height; height from `height`, else `building:levels` times 3 m, else a guess from footprint size and zone. Roofs from `roof:shape` where given, else pitched for houses and flat for blocks. Far buildings use low-detail boxes.
- Work runs off the main thread in chunks, handed to the renderer under a per-frame time budget.
- **Build order by difficulty:** road, mountain road, woods, alpine grass, rocks and scree, trails and gravel, water and coast, village, **city last**.

### 4.7 Seasons (and weather, later)

The season comes from the **current date at the course location** (the southern hemisphere flips it) by default. A setting (Courses > Live view > Season) forces Spring, Summer, Autumn or Winter; "Auto" is the default. The season is an input to every layer, so it needs no separate scenes.

Consequence for the spike: today (December) "Auto" gives winter at the Grossglockner, so snow and bare trees appear. As far as I know the real road is closed to traffic in winter, but that does not matter for the render. The spike must be judged in both Summer and Winter.

| | Spring | Summer | Autumn | Winter |
|---|---|---|---|---|
| Deciduous trees | Light fresh green, blossom on fruit trees | Full dark green | Yellow, orange, red; falling leaves on the path | Bare branches (separate leafless trees); a few dry leaves |
| Conifers | Fresh tips | Dark green | Larch turns golden | Snow on branches at altitude |
| Grass and fields | Bright green, flowers appear | Green, dry yellow in hot biomes | Brown and faded | Brown or under snow |
| Ground and surfaces | Wet, mud after melt | Dry, dusty trails | Wet leaf litter, puddles | Snow, packed snow, ice on shade |
| Snow cover | Only at altitude | Glaciers and highest peaks only | Highest slopes first snow | Down to valley level in cold climates |
| Light and sky | Soft, clear | High sun, long days | Low golden light, mist | Low sun, short days, pale blue light, long shadows |
| Water | Full, clear | Clear, blue | Cooler tint | Frozen edges where cold |

- **Snow line** (starting values to tune, not sourced): in the Alps about 800 to 1,000 m in winter, 1,800 m in spring, 2,800 m in summer, 2,200 m in autumn; shifted by latitude. Snow is a **shader** driven by altitude, slope and the season value (more snow on flat ground, less on steep rock), so it costs little.
- Autumn and spring colours are per-instance tints on the same tree meshes; only the winter bare-tree variant is a separate mesh.
- The sun path uses the date, so winter has low sun and long shadows without extra work.
- **Weather** (rain, fog, wind) can use the same hooks later; real weather data (for example snow depth from a weather service) is possible and still to verify.
- Southern hemisphere and tropics: seasons follow the same logic; the tropical biome mostly has "wet" and "dry" instead of four seasons.

## 5. Streaming on the fly (no preparation step)

Because the route is known, the app fetches **ahead of the rider in route order**:
- A look-ahead window (distance covered plus a few kilometres, more at higher speed) is fetched and generated continuously: heights, land cover, surfaces and buildings for a corridor about 1 km each side (coarser further out).
- Everything fetched is **cached on the device** (size limit, "clear" button). A repeated ride starts instantly and works offline.
- Never stall: a late tile shows a coarse version (land-cover colours, no small objects) and refines when data arrives. The workout engine never waits for the renderer.
- A short loading phase for the first kilometre runs during the count-in.
- Wi-Fi by default; a setting "Live view on mobile data" (off by default) with the expected download size shown.
- OSM: **one request per course** for the corridor, cached by course. The public Overpass servers are for light use, so this must stay to one request per course and ride, with mirrors as fallback. For a public release, see the note in section 3.
- Worldwide: terrain tiles and OSM are global; there is no region lock. Quality of OSM detail varies by country, so the generator needs good fallbacks for missing tags (neutral look based on climate and slope).

## 6. Closing the quality gap

Ranked by effect for cost:
1. **Lighting and atmosphere**: sun angle, haze, soft shadows, bloom, colour grading. This changes the look more than geometry; in the stylised look it matters even more.
2. **Well-made plant and rock variants** with wind motion. *(Wind, leaves, needles and bark built 29 Dec: `PlantDetail`; the shapes are the old ones.)*
3. **Ground detail**: blend ground textures near the camera so the ground never looks blurry.
4. **Hero scenery on famous routes**: hand-tuned scenery for a few built-in courses.
5. Later: photo ground (Natural style), photogrammetry captures.

## 7. Performance, battery, heat (baseline: iPhone 15)

- One quality baseline tuned on the iPhone 15; newer phones get "High" (longer draw distance, more vegetation, shadows). Older phones keep the 2D map.
- Targets to confirm in the spike (not measured facts): 30 fps default, 60 fps option on Pro models, under about 1.5 GB of memory, a hard cap on visible triangles, level of detail and instancing for plants and buildings.
- A one-hour ride must not overheat: 30 fps cap (the automatic lowering of quality by thermal state was dropped on 20 Dec), 3D updates pause when the screen dims or the app leaves the foreground.
- The stylised look helps: simpler materials and fewer shader effects than a photo look.
- Presets: Low, Medium, High (draw distance, shadows, vegetation and building density).

### 7.1 Render pipeline: what is worth adding (28 Dec 2026)

Ten techniques were checked against the renderer and the iOS 27.3 SDK. Nothing here is measured; the judgements on cost and look are estimates until the device runs. PBR, normal maps, shadow maps, global illumination and reflections all need lit materials, which were dropped on 19 Dec (everything is unlit), so one lighting test decides about them together.

| Technique | Verdict | Reason |
|---|---|---|
| Level of detail, occlusion culling | Built | Terrain detail by distance to the route and simpler plants beyond 200 m (28 Dec). `OcclusionCullingComponent`: Playground switch "Skip hidden things (test)", off; no gain, also measured with a loaded chip (31 Dec, `Plans/engine-review.md`) |
| Shadow map | Test built (28 Dec) | Playground switch "Sun shadows (test)", off: ground and road receive, 120 m, colours unchanged in the simulator; at most about 0.6 ms on a Mac with a loaded chip (31 Dec; the 4 to 5 ms named here before proved nothing); to be judged on the device (frame rate, heat, flicker) |
| PBR | Test built (29 Dec), no clear gain | Playground switch "Lit surfaces, with sun shadows (test)", off: looks almost like the shadow test; `ToneMappingComponent` changed nothing visible. You decide on the device whether it stays |
| Instancing | Measured (29 Dec), not built in | 8,000 trees in the simulator: same graphics time, 127 MB less memory, 4 to 25 ms instead of about 315 ms to build. With today's number of plants that is only a few MB; to be used when forests become denser |
| Bloom, contact shadows, light grading | Test built (29 Dec) | `BloomComponent` had no effect in the simulator, but an own effect on the finished picture works: Playground switch "Picture effects (test)", on since 31 Dec; to be judged on the device (frame rate, heat, edges) |
| Normal maps | Built (31 Dec) | Ground, roads and walls, computed in the shader nodes without PBR (`SurfaceRelief`, `NormalMap`, `WallRelief`); on from the start |
| Particles | Built; with a particle system for drops, mud and stones since 31 Dec (`RideParticles`) | Dust, spray and snow (`GroundPuffs`, 28 Dec), confetti at the finish (`FinishConfetti`, 29 Dec); rain and snow work without |
| Blender | Optional | A tool for assets, not a render stage: figure, bike, a few landmarks; scenery stays generated from the map |
| Global illumination | Not in real time | None found in the SDK; an ambient light from the sky instead; baked probes do not suit a streamed world |
| Screen space reflections | No; sky mirror built as a test (29 Dec) | Not in the SDK; lakes, rivers and wet roads can show the sky texture instead: Playground switch "Sky in water and wet roads (test)", off; since 31 Dec also the hills, houses and boats, drawn a second time (`MirrorRender`), on |
| Volumetric clouds | No | Too much heat for a sky seen from the road; the cloud dome is drawn sharp instead since 30 Dec (`CloudDetail`, `CloudGraph`) |

**Order:** (1) terrain triangles and level of detail for the plants: built 28 Dec, to be seen on the device; (2) Release run of 30 minutes on the iPhone; (3) instancing; (4) the lighting test behind a Playground switch, compared by screenshots, frame rate and heat: the shadow part is built (28 Dec, before (2) and (3), because it does not depend on them), PBR surfaces are not; (5) normal maps if the lit look wins (bloom: tried and left out). If the lighting test fails, the scene stays unlit and shadow map, PBR and normal maps are dropped.

**Order since 29 Dec** (you asked for the rest of the table): picture effects (built), sky reflection on water and wet roads (built), `OcclusionCullingComponent` (built), confetti at the finish (built), PBR test (built), instancing as a measured try (done: not built in). All of it is built or decided; what is left is your look on the phone. **Frame cap: blocked**, `RealityView` has no public setting for the frame rate.

## 8. Fit with the app

- **Ride screen:** the map slot gets a switch: Map, Live view (and optionally Fly-over). The 3D view can fill the screen with a transparent HUD like the sample, in landscape.
- **Inputs:** distance covered (`EngineState`) for position, live speed for camera and animation, cadence and speed for the figure, terrain slope for lean.
- **Settings:** Courses > Live view: style, camera mode, quality, jersey colour, time of day, season (Auto or fixed), biome override per course, mobile data, cache size.
- **25 features in five groups (built 30 Dec 2026, all on, not seen on a device yet):** *sky:* night-shining clouds, shadow of the Earth with the pink band, lens clouds, satellites, distant sheet lightning; *animals:* eagle, swallows, crows on fields, fox at dusk, hare; *village:* cats, chickens, parasols, light of televisions, strings of lights in winter; *road:* snow poles, reflectors in the bike light, snow plough, timber lorry and coach, parked cars; *land:* beehives, raised hides, log piles, water lilies, paddlers. Details: progress log and `ARCHITECTURE.md`.
- **Twelve render features (from 30 Dec 2026, each built by an agent of its own on a common frame):** (1) procedural noise for mud and ground, (2) normal maps, (3) roughness, (4) better contact shadows, (5) light of the sky from an HDR picture made of our own sky, (6) soft shadows of trees, (7) reflections of the land in water, (8) particles for splashes and debris, (9) light inside the snow (subsurface scattering), (10) better sun rays, (11) motion blur, (12) colour grading. They reopen two older decisions: "no normal maps" and "everything is unlit". **All twelve are built (31 Dec) and measured together in the simulator.** **All twelve and the picture effects are on from the start (31 Dec, your decision).** The dearest by reliable figures (31 Dec, `Plans/engine-review.md`): contact shadows (1.5 to 2.1 ms on a Mac before, 0.9 to 1.2 since then) and reflections of the land (some milliseconds of the main thread for each picture); the figures named here before proved nothing. Smaller than planned: particles (no soft clouds, no snow powder). Next: your look on the device, with frame rate and heat; then, if soft shadows should stay, a small shadow picture of our own for the rider as well. The pauses on the iPad (report of 30 Dec: 44.5 FPS on average, 1 % low 10, one mesh job of 135 ms on the main thread): the mesh jobs are off the main thread since 31 Dec (simulator: longest job 524 before, 3 to 5 ms now, once 16), to be confirmed on the iPad. Open: the cost of the land in the water on a device, a pause of about 0.1 s now and then after no work of ours, and thin stripes of ground in the Danube at the far bank (Wachau km 12.6, looking 20 degrees to the right). The stripes: both builds show them when everything is loaded; the old one was sometimes clean, probably when the water was laid on the coarse heights (about 0.9 m higher there) before the fine ones came. Known: the water lies 0.35 m over the fine heights there and the fine ground is drawn, so the drawn ground must differ from `TerrainSampler.height`. Tried without any effect: water built again when finer heights come, smaller triangles at bumps, water only on the heights of drawn tiles.
- **No multiplayer:** no accounts, no server, no other riders. Everything stays on the device. Possible later without any network: a "ghost" of your own earlier ride on the same course.
- **Scenery lab (debug screen):** pick surface, setting, biome, season and time of day and render a fixed spot without riding. This lets you judge every combination quickly and send me screenshots, since I cannot see the app. It is also the main visual test aid.
- **Code layout:** ErgoLabKit gets the testable logic: camera rig, tile planning, the four labelling layers, scatter rules, building height rules, season and snow-line rules, sun position, style data, cache keys. The app gets the RealityKit view, loaders and shaders.
- **Tests:** CI covers the logic (labelling from sample tags, determinism of scatter, season rules, snow line, sun position, tile planning). **Visual quality cannot be tested by CI and cannot be checked by me.**

### 8.1 HUD (from the references)

The HUD is plain SwiftUI over the 3D view, independent of the renderer, and mostly reuses data and views ErgoLab already has. It can be built and shipped over the existing map screen before the renderer exists.

| HUD element (reference) | ErgoLab source |
|---|---|
| Top centre bar: speed, distance, altitude, elapsed time, progress line | Live metrics, `EngineState`, course track |
| Big power number with "hold 190 W for 5 min" target card and countdown | Workout engine target and segment time or distance remaining |
| Power bar coloured by zone, cadence, heart rate, average power, W/kg | Live metrics, FTP and zones from the profile |
| Interval list panel (left, picture 1) | The segment table and `upcoming(...)` already in the engine |
| Elevation profile with current position and grade in % (top right) | Existing profile chart, course heights, current grade |
| Minimap with the route (top right) | Existing `CourseRideMap` |
| Running: pace, mile or km splits, average pace, heart-rate zone bar (picture 4) | Live pace; splits computed from distance covered |

**Not taken (multiplayer or social):** riders nearby list, "Ride On" thumbs, versus and race panels, leaderboards, drops and XP, the airship.

Design rules: landscape first, translucent panels with large glanceable numbers, panels individually switchable in the settings, safe-area aware, compact layout in portrait.

## 9. Phases (rough sizes, for planning only)

| Phase | Result | Rough effort |
|---|---|---|
| 0. Spike | One course (Grossglockner road): terrain mesh from Terrarium tiles streamed along the route, procedural ground in the stylised look, simple sky and light, camera at real speed, no figure. Measures frame rate, memory, tile sizes, heat on an iPhone 15 | 1 to 2 weeks |
| 1. Fly-over (option A) | MapKit 3D camera as a cheap mode | a few days |
| 2. Cycling MVP | Ribbon with the road surfaces, sky and light, figure with cadence, HUD, chase and handlebar cameras, streaming and cache, scenery lab; settings: countryside road, mountain road; summer | 4 to 6 weeks |
| 3. Running and nature | Runner figure, camera and contact effects. Order by your priorities: (a) **mountain**: alpine meadow, rocky trail, rock slab, scree, rocky ridge; (b) **woods**: forest trail with roots, needle and leaf carpet, forest road, muddy trail; (c) **rock roads** (I read this as rocky gravel roads and stony tracks, like picture 4): loose gravel, compacted gravel, rock cuts and boulders beside the road. Then the rest: grass paths, boardwalk, stairs, heath, water edge | 5 to 7 weeks |
| 4. Seasons and biomes | Season input for all layers, snow shader, autumn tints, bare trees, biome kits (Mediterranean, boreal, desert, tropical), sand, snow and ice surfaces | 3 to 5 weeks |
| 5. Village and city | Buildings with height rules, facade and roof materials, skyscrapers, street furniture, tunnels, bridges, load control | 4 to 6 weeks |
| 6. Style system | `SceneStyle`, pack loading, Natural and Comic as proof | 3 to 4 weeks |
| 7. Polish | Sound by surface, time of day, hero routes, weather, App Store material | open |

Efforts assume a developer who can test on a device each day; they are estimates, not promises.

### 9.1 Spike definition (phase 0), if you give the go

**Course:** the built-in "Grossglockner High Alpine Road" (Bruck, Fuscher Toerl, Hochtor, Heiligenblut). Hairpins, tree line, alpine meadow, rock and snow all appear on one route, so it covers the mountain-road and mountain look. Risk to check first: the built-in course has only four waypoints and is resolved by MapKit directions, so I will check how well the route line follows the real hairpins; if it is too coarse, a GPX of the road is needed.

**Scope:**
- Terrain tiles streamed along the route in route order, cached; terrain mesh with several levels of detail out to many kilometres.
- Stylised ground by altitude and slope (grass, rock, scree, snow), a first slope-driven rock material.
- Road ribbon with markings, edge wear and guard rails at drops.
- Gradient sky, sun, haze bands, soft shadows; far mountains.
- A few test plants: one conifer, grass cards with flowers, boulders.
- A placeholder marker for the rider; camera follows at real speed from a simulated ride (speed slider for testing).
- Season switch (Auto, Summer, Winter) and time of day.
- Measurement overlay: frame rate, memory, triangles, thermal state, tile data per kilometre.
- Not in the spike: the rider figure, OSM data, villages and cities, HUD, styles other than "Stylised".

**Success criteria (to be confirmed or adjusted by you):**
1. On an iPhone 15: average at least 30 fps with no long drops during a 30-minute simulated ride at 40 km/h.
2. Memory stays under about 1.5 GB.
3. Thermal state does not reach "serious" within 30 minutes.
4. Data volume per kilometre of route is measured and reasonable.
5. You judge screenshots in Summer and Winter as "same family" as references 1, 2 and 4.

**If it fails:** reduce draw distance and plant density first, then try Metal for the terrain, and only then reconsider the stylised ambition or the minimum device.

**What I need from you:** build and run on your iPhone 15 after each step, and send screenshots, a short screen recording and the measurement overlay. I cannot see or run the app here.

### 9.2 Progress (20 Dec 2026)

The spike runs in the **Playground** tab; the real live workout is unchanged. HUD work is postponed until the render engine is settled (your decision). The full, current list lives in `Plans/live-view-progress.md` (log, open points) and `ARCHITECTURE.md` section 9.2 (how each part works); this table is the overview against the phases above.

| Plan item | State on 20 Dec | Notes |
|---|---|---|
| Terrain from free Terrarium tiles, rings z14 / z12 / z10, disk cache | Done | Persistent cache with size limit, the whole course is fetched ahead in the background; fine grid near the road by default, coarser further away (28 Dec); terrain triangles and the height lookup agree (nothing floats) |
| Procedural ground by altitude, slope, season and sun, with grain, stones and rock layers from close by (29 Dec, not seen on a device); sky; time of day; season Auto or forced | Done | Ground colour from OpenStreetMap land cover (forest, meadow, scree, rock, glacier, water, urban) |
| Road ribbon, surfaces, guard rails, marker posts, junctions, roundabouts, bridges | Done, not all seen on a device | Surface from the map, streets with stop lines and crossings, bridges (levelled road, slab, piers), kilometre signs |
| Running surfaces (phase 3: mountain, woods, rock roads) | Built 28 Dec, seen in the simulator | Ten kinds of path from the map, stones, roots, ferns, marks; sound by surface, dust and spray since 28 Dec; stairs, grass tracks, sand, mud and puddles in rain since 29 Dec |
| Trees, bushes, flowers, rocks, dense grass beside the way | Done | Dense grass, and leaves, needles, bark and wind in the trees since 29 Dec, not seen on a device; kinds by altitude; the density follows the quality setting |
| Water (lakes, rivers) | Done, being refined | Flat lakes, draped slopes, big lakes in rows, houses cut out of the surface; never on hillsides |
| Life and light in the landscape (30 Dec): shadows of clouds, rainbow, aircraft, balloons, reeds, boats, moving cows and sheep, trees in blossom, butterflies and fireflies, glow on the mountains, shooting stars, petals, breath in the cold, wake of the boats, trains with barriers, oncoming cars, hikers, marmots and chamois, Milky Way, glare of the sun, reeds in the wind, paragliders, oncoming cyclists, spray behind cars, drifting snow, whirling leaves, swans and ducks, roe deer, one level for a lake, path of the moon, ice on lakes, aircraft lights, burner flames, light of cars on the road, motorcycles, tractors with a trailer, people and flags at the finish, rings of rain and fish on lakes, ring around sun and moon, warning lights, lamps in fog, bats, moths, floating seeds, turning car wheels, snow behind cars, glints on snow, icicles, snow sliding off trees, moving water in fountains, sprinklers, laundry, scarecrows, dogs of hikers, herons, turning wheels of motorcycles and tractors | Built, seen in the simulator, not on a device | Limits of each in `ARCHITECTURE.md` 9.2 |
| Buildings | Done (phase 5 started early) | Storeys, roofs with overhangs, windows, doors, wall textures, churches, street lamps |
| Cyclist and runner figures | Done | Lofted, shaded limbs; about 8,000 / 5,500 triangles per pose mesh |
| Camera modes | Done | Chase, far chase, handlebar with arms and hands |
| Measurement overlay, "Copy report" | Done | |
| OSM data (surfaces, land cover, buildings) | Done | Overpass servers without a key, cache by window |
| Map details beside the route (signs, fences, furniture, landmarks, lifts, power lines, cliffs, crops, piers) | Built and unit tested (569 tests pass), not seen on a device | 20 Dec: see "Built on 20 Dec" below and the table "Map details at a glance" in `ARCHITECTURE.md` 9.2 |
| Tunnels, road bridges, level crossings, railway bridges and tunnels | Built and unit tested, not seen on a device | The ride's road is levelled through bridges and tunnels, the rider and camera stand on it, the sun dims in tunnels |
| Settings | Reviewed 20 Dec | Always on: land cover, glaciers, water, other roads, road surface from the map, download ahead; removed: shading, plant shadows, heat governor, "map turns"; kept: fine grid, side map, flip rows (decision pending), plant density |
| Unit tests | Pass | First run found 82 issues (about 6 causes), fixed; the run of 20 Dec 14:25 (569 tests in the whole package) needed three test fixes and then passed; `LiveViewTests.swift` has about 275 of them |

**Built on 20 Dec (untested on a device):** traffic signs from the map (speed limits, stop, give way, priority road, town signs; `TrafficSignMesh`), fences, hedges and walls (`BarrierMesh`), a smooth shore (trapezoid strips in `WaterMesh.addRows`), houses cut out of rivers and slope water too, power lines and lifts (`WireMesh`), cliffs and single rocks (`CliffMesh`), street furniture (`FurnitureMesh`; lamps, benches, bus stops, signals, picnic tables, shelters, fountains, bollards, gates, guideposts, boards, waste baskets, bicycle racks), vineyard and orchard rows (`CropMesh`), landmarks (`LandmarkMesh`; crosses, shrines, towers, chimneys, water towers, wind turbines, lighthouses, windmills), tunnels (`TunnelMesh`), cabins and chairs on lifts, pavements beside the ride's road and other streets, level crossings, railway bridges and tunnels, piers; street lamps only from the map.

**Not done yet (in the order I suggest):** look at the new map objects on a device (they compile and pass their unit tests, but nobody has seen them); a Release build measured on the iPhone 15 for 30 minutes (decides the engine question), the frame cap (the automatic quality by thermal state was dropped on 20 Dec), more traffic signs (signs the map only has on the way, the Austrian priority road sign), lane arrows, scenery lab screen, the HUD. The running surfaces of section 4.6: paths, tracks, earth, forest, rocky trails and boardwalks are built (28 Dec); contact effects (dust, spray, snow) and sound by surface too; stairs, grass tracks, sand and mud since 29 Dec; shingle is not, and scree looks like a rocky trail.

## 10. Risks

| Risk | Effect | Counter |
|---|---|---|
| Look does not reach expectations | Disappointment after weeks of work | Phase 0 first, judged on your iPhone 15 against the reference pictures; lighting before geometry |
| Too many surface and setting combinations | Endless asset work | Composition of four layers with shared kits; scenery lab to check combinations |
| Frame rate and heat on long rides | Unusable | Presets, 30 fps, thermal handling, fallback to map |
| Streaming hiccups | Pop-in, stalls | Look-ahead in route order, coarse first, cache |
| OSM load and limits with a public free app | Missing data, blocked requests | One request per course, cache, mirrors; own extract or tile server before a wide release |
| Patchy OSM data worldwide | Wrong or empty scenery | Fallback rules from climate and slope; neutral generic look |
| Season and snow guesses wrong for a place | Snow in the wrong place | Start values to tune, manual season and biome override, optional real data later |
| Procedural plants and figure look plain | Less impressive | Stylised look, lighting first, replace kits later through the same interface |
| City scenes too heavy | Frame drops | City comes late; level of detail, building cap |
| Licences and attribution | Cannot ship or must credit | Credits screen, verify each source, keep sources replaceable |
| Rights: look of existing games, film and book worlds | Store or legal problems | General style only; original themes; no protected names or designs |
| I cannot run or see the app here | Slow visual iteration | Screenshots and recordings from you; scenery lab; logic in the testable package |
| iOS 27 API changes | Rework | Small renderer interface around RealityKit |

## 11. Open decisions

Settled: spike course (Grossglockner), reference pictures, running priorities, season default, engine (RealityKit, 18 Dec), "rock roads" = gravel roads.

1. **Engine measurement:** a Release build on the iPhone 15, 30 minutes, "Copy report" (criteria in 9.1). Open until the numbers are in.
2. **HUD:** postponed; decide after the render engine.
3. **Public release of the map data:** one request per window and a cache are in place; a wide release needs an own extract or tile server (section 3).
4. **Running scenery order after the mountain and woods surfaces** (built 28 Dec, with the boardwalk): stairs (built 29 Dec, with a small question of their own, so nothing is loaded again), sand and mud (built 29 Dec), heath, water edge, in that order unless you say otherwise.
5. **Flip texture rows:** keep the switch until the ground textures are compared on a device with it on and off (20 Dec: "keep the toggle for now").
6. **Next map details:** lane arrows, traffic lights that change and riding in the right-hand lane are built since 29 Dec. Lift cabins move and houses have balconies and dormers since 28 Dec, direction boards and guidepost texts are built since 29 Dec. Waiting for the first look on a device.

## Sources
- Apple developer forums on MapKit realistic elevation and overlays: https://developer.apple.com/forums/thread/825523
- Apple developer forums on the iOS 27 Maps 3D view and MapKit: https://developer.apple.com/forums/thread/840376
- basemap.at products: https://basemap.at/en/category/products/
- Google Map Tiles API policies (not readable here, to be checked): https://developers.google.com/maps/documentation/tile/policies
- AWS Terrain Tiles: https://registry.opendata.aws/terrain-tiles
- Province of Tyrol, free laser scans and orthophotos: https://tirol.gv.at/sicherheit/geoinformationen-karten/freie-laserscandaten-und-orthofotos
