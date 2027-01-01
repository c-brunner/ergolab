# Review of the 3D code and of the engine (31 Dec 2026)

Question: get the most out of RealityKit, review the whole code base with fresh eyes, and say whether an existing 3D engine or framework would make more sense. Everything here was measured on a Mac (Apple M4) in the simulator of iOS 27. **Nothing was measured on an iPhone or iPad.** That is the largest gap of this review.

## Result

- **Stay on RealityKit.** The costs that were found lay in our own code (the shader of the contact shadows, meshes and textures made on the main thread at their first use). They would move along to any other engine. None of the tripwires of the study of 18 Dec (below) is known to be hit, but only a device can say so.
- **A frame costs the graphics chip 0.6 to 0.9 ms less of about 4.7 ms** (13 to 19 %), with the same look. The gain comes from the contact shadows and the last picture pass.
- **The longest queued job of ours on the main thread** fell from 21 to 31 ms to 3 to 5 ms (once 16 ms in 15 rides). The frame rate in the simulator did not change by it.

## A figure that proved nothing

The "graphics chip ... ms a frame" of the live view report is the time a frame spends on the chip. The chip lowers its clock when there is little to do, so the figure stays about the same with more or less work. **All conclusions drawn from it before 31 Dec, 12:00, are void:** the cost of single features, "graphics time about the same", and "terrain in squares is slower". The report now says so beside the figure.

Two ways that do measure work:

1. *Loaded chip:* a test build adds a constant extra load that keeps the clock up, and switches one thing at a time on and off. Noise 0.1 to 0.3 ms.
2. *Shader bench:* a small Mac program runs our picture passes on captured frames. Noise about 0.3 %.

The shader bench is not part of the repository. The first one is since 1 Jan 2027 a button in the Playground ("Measure the load of the graphics chip"), so that it works on the iPhone and the iPad too.

## Where the time of a frame goes

Loaded chip, state before this review, three places (Wachau, Gerlos, Woerthersee), Mac:

| Part | ms a frame |
| --- | --- |
| Everything we draw | about 4.7 |
| Picture passes together | 1.3 to 2.7 |
| of these the contact shadows | 1.5 to 2.1 |
| of these the sun rays (only with the sun in the picture) | up to 0.7 |
| Ground | 0.3 to 0.8 |
| Sun shadows | up to 0.6 |
| Details at the road | up to 0.8 |
| Any other single part | 0.3 or less |
| Occlusion culling | no gain |

The parts do not add up exactly: each is measured by leaving it out.

156 to 211 models, about 92 of them in view, 0.8 to 1.2 million triangles in view. So there is no crowd of objects and no single dear material; the passes over the whole picture were the only large item.

## What was changed

**Contact shadows.** The pass was bound by reading memory, not by arithmetic: simpler formulas alone changed nothing (1.652 and 1.651 ms). It now reads a small distance picture (half size, 16 bits, logarithmic, error below 0.02 % from 0.2 to 1,000 m) in place of the full depth.

| Shader bench, ms | Before | After |
| --- | --- | --- |
| Contact shadows with distance picture: lake, Wachau, Gerlos | 1.65, 1.50, 1.84 | 0.66, 0.67, 0.75 |
| Last pass: lake, Wachau, Gerlos | 0.84, 0.88, 0.94 | 0.63, 0.69, 0.67 |

The error against the exact result (all 16 directions averaged) is the same as before within 2 %. The picture differs by more than one step of 8 bits in 0.4 to 1.2 % of the pixels. A plain 16-bit float was tried and left out: 35 to 45 % more error.

In the app itself (loaded chip, old and new build at the same places, sun and season):

| ms a frame | Lake km 3 | Wachau km 5 | Gerlos km 2, winter |
| --- | --- | --- | --- |
| Everything we draw | 4.64, now 4.04 | 4.62, now 3.90 | 4.69, now 3.82 |
| Picture passes | 2.23, now 1.72 | 1.28, now 0.85 | 2.70, now 1.93 |
| Contact shadows | 1.56, now 1.07 | 1.45, now 0.93 | 1.92, now 1.16 |

The gain in the app is smaller than in the shader bench, which runs the passes alone. The figures of the app are the ones that count.

**Sun rays.** The way to the sun is now looked up in the same small distance picture. Shader bench, five frames, two of them with the sun in or near the picture: 0.42 to 0.64 ms before, 0.29 to 0.41 now; in the picture at most 2.5 steps of 8 bits different, in 0.1 % of the pixels at one place and nowhere more than one step at the others. The distances reach 13 km for it, with coarser steps from 800 m on; coarser steps everywhere put dark dots on flat ground (the test for the stripes of the iPhone found them). Not measured again in the app.

**First use.** RealityKit makes a texture or mesh at once on the main thread when asked in the usual way. Pictures of roads, walls and streams, the meshes of animals, cars, birds, train, boats, wakes and lifts are now prepared off the main thread, before they are needed. Rides of 50 s, before and after:

| Ride | FPS | Late frames (over 25 ms) | Longest queued job, ms |
| --- | --- | --- | --- |
| Wachau, 140 km/h, 7 rides each | 55.1 to 56.4, now 54.7 to 56.3 | 93 to 122, now 92 to 134 | 22 to 26, now 4 to 5 |
| Lake, 35 km/h, 7 rides each | 57.3 to 58.4, now 57.2 to 58.7 | 18 to 50, now 14 to 74 | 21 to 28, now 3 to 5, once 16 |
| Gerlos, 140 km/h, 1 ride each | 58.7, now 59.0 | 12, now 10 | 31, now 4 |

So the longest jobs are clearly shorter, but **frame rate and late frames in the simulator did not change** beyond the scatter. **The remaining late frames come from the land mirrored in the water** (Wachau 126 with it, 12 without). It is a second RealityKit renderer, and in the simulator it mostly waits for the graphics driver. What it costs on a device is not known.

**Outside the live view.** Ride screen, archive, reports and file reading were read and are sound. Corrected: a forced iCloud sync asked for while another one ran was dropped; three unused properties of `RideRecord` that decoded the whole ride were removed.

## Looked at and left out

| Idea | Why not |
| --- | --- |
| Occlusion culling | No gain at any place |
| Instancing, `LevelOfDetailComponent`, `LowLevelMesh` | They solve costs we do not have (few models, meshes already made off the main thread) |
| Terrain in squares | Was judged by the void figure; ground costs 0.3 to 0.8 ms in total, so little to gain. Open, not ruled out |
| Fewer mirror pictures | The land would move in visible steps |

## Found, not changed

- `PlaygroundScene.swift` had about 6,650 lines. **Split 1 Jan 2027** into a main file of about 1,050 lines and 17 extensions by subject, without any other change.
- The iCloud sync every 15 minutes took its snapshot on the main thread, also during a ride. **Done 1 Jan 2027** (300 rides, simulator: 21 to 33 ms before, 0.1 to 0.5 now).
- Small pieces still on the main thread: a tiny texture at tunnel mouths (2 to 3 ms), coarse tiles cut again (about 4 ms), ice and gates (up to 3 ms), the audio engine at its first sound (7 to 17 ms, once).

## Would another engine make more sense?

| | For | Against for this app |
| --- | --- | --- |
| **RealityKit** (today) | Part of the system, SwiftUI around it, no licence, no added size, Apple's recommended way | Closed: depth only without its own edge smoothing, no slanted near plane, no passes in the middle of the frame |
| **Unity as a Library** | Mature renderer and tools | Full screen only on iOS, memory not given back completely, no restart after quitting; licence by turnover (Personal up to 200,000 dollars in 12 months) |
| **Godot** (libgodot, SwiftGodotKit) | Free, open, MIT | One instance per process, no iOS simulator, needs special branches |
| **Unreal** | Best picture | Very large. Its licence page could not be read by the tool, so the terms are not checked |
| **SceneKit** | Close to what we have | Set aside by Apple, which recommends RealityKit |
| **Filament** (Google) | Apache 2.0, Metal on iOS, has contact shadows, ambient occlusion, dynamic resolution, fog | C++ only, materials compiled for each release, no word on mirrors of the land in its feature list |
| **Own Metal renderer** | Full control: mirror in the same frame, edge smoothing with depth | Everything to be written and kept up by us |

A change means writing the app's scene code again, about 10,600 lines in `App/Playground`; the mesh code in the Kit is largely free of RealityKit and would stay.

**Tripwires** (from 18 Dec, unchanged; look again when one is hit on a device): below 30 FPS on average after the cheap fixes, thermal state "serious" within 30 minutes, memory above about 1.5 GB, or a look RealityKit cannot give. New: with what is known now, the first candidate would be a Metal renderer of our own, not Godot, because the weak points are the mirror and the depth with edge smoothing, not tools or licences. Filament only if it is confirmed that it can draw a mirrored view.

## Next

A report from the iPad and the iPhone on the same course as before, after a measurement with the new button at a lake (Woerthersee km 3). If the mirror is dear there, it is the first thing to rework.

## Sources (read 31 Dec 2026)

Unity: <https://docs.unity3d.com/Manual/UnityasaLibrary-iOS.html>, <https://docs.unity3d.com/6000.2/Documentation/Manual/UnityasaLibrary.html>, <https://unity.com/legal/editor-terms-of-service/software>. Godot: <https://github.com/migeran/libgodot>, <https://github.com/tonyarnold/swiftgodotkit>, <https://christianselig.com/2025/05/godot-ios-interop/>. Apple: <https://developer.apple.com/videos/play/wwdc2025/288/>, <https://developer.apple.com/documentation/realitykit/bringing-your-scenekit-projects-to-realitykit>, <https://developer.apple.com/videos/play/wwdc2026/279/>. Filament: <https://github.com/google/filament>.
