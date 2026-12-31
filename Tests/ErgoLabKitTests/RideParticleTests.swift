// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import simd
@testable import ErgoLabKit

@Suite struct RideParticleTests {
    private static let speeds: [Float] = [2.5, 5, 8, 12, 20], reach = RideParticles.reach(behind: 4.5)

    private func thrown(_ surface: RoadSurface, _ rain: PrecipitationKind = .none, _ season: LiveSeason = .summer, snowy: Bool = false, tunnel: Bool = false, speed: Float = 8, shoe: Bool = false) -> [RideParticles.Kind: RideParticles.Look] {
        RideParticles.thrown(.on(surface, snowy: snowy, precipitation: rain, season: season, inTunnel: tunnel), surface: surface, precipitation: rain, inTunnel: tunnel, speed: speed, grade: 0, isShoe: shoe, reach: Self.reach)
    }

    @Test func mudFliesWhereItsPuffsAreNotDrawn() {
        for surface in RoadSurface.allCases {
            for rain in PrecipitationKind.allCases {
                for season in LiveSeason.allCases {
                    for snowy in [false, true] {
                        for shoe in [false, true] where GroundPuffKind.on(surface, snowy: snowy, precipitation: rain, season: season, inTunnel: false) == .mud {
                            #expect(thrown(surface, rain, season, snowy: snowy, shoe: shoe)[.clods] != nil)
                        }
                        #expect(thrown(surface, rain, season, snowy: snowy, tunnel: true).isEmpty)
                        #expect(thrown(surface, rain, season, snowy: snowy, speed: 0).isEmpty)
                    }
                }
            }
        }
    }

    @Test func theirSquaresAreTooSmallToBeSeen() {
        // (The depth is written for the whole square of a particle.)
        var looks = [RoadSurface.asphalt, .trail, .gravel].flatMap { thrown($0, .rain).values } + thrown(.gravel).values
        let fall = RideParticles.Fall(place: .zero, way: SIMD3(1, 0, 0), width: 5, strength: 1)
        looks += [RideParticles.splash(speed: 8, grade: 0, isShoe: false, reach: Self.reach)!, RideParticles.atFall(fall, season: .summer, away: 20)!]
        looks.append(RideParticles.behindVehicle(.carSpray, speed: 15, half: 0.75, near: 30)!)
        #expect(looks.count >= 7)
        for look in looks { #expect(look.size + look.sizeSpread < 0.04) }
    }

    @Test func everySurfaceThrowsUpItsOwn() {
        #expect(Set(thrown(.asphalt, .rain).keys) == [.drops] && thrown(.asphalt).isEmpty)
        #expect(Set(thrown(.trail, .rain).keys) == [.clods] && thrown(.trail).isEmpty)
        #expect(Set(thrown(.gravel).keys) == [.stones] && Set(thrown(.gravel, .rain).keys) == [.drops])
        #expect(thrown(.trail, .none, .winter, snowy: true).isEmpty && RideParticles.behindVehicle(.carSnow, speed: 15, half: 0.75, near: 30) == nil)
        #expect(thrown(.sand, .rain).isEmpty && thrown(.gravel, .none, .winter).isEmpty)
        // A faster wheel throws up more, and higher.
        let slow = thrown(.asphalt, .rain, speed: 3)[.drops]!, fast = thrown(.asphalt, .rain, speed: 11)[.drops]!
        #expect(fast.rate > slow.rate && fast.velocity.y > slow.velocity.y)
    }

    @Test func dropsLandWhenTheyEnd() {
        for speed in Self.speeds {
            let looks = [thrown(.asphalt, .rain, speed: speed)[.drops], thrown(.mud, speed: speed)[.clods], thrown(.gravel, speed: speed)[.stones], RideParticles.splash(speed: speed, grade: 0, isShoe: false, reach: Self.reach)].compactMap { $0 }
            #expect(looks.count == 4)
            for look in looks {
                let height = look.velocity.y * look.life - look.gravity * look.life * look.life / 2
                #expect(abs(height) < 0.02)
            }
        }
        // On a slope they fly along it.
        let up = RideParticles.splash(speed: 5, grade: 0.1, isShoe: false, reach: Self.reach)!, level = RideParticles.splash(speed: 5, grade: 0, isShoe: false, reach: Self.reach)!
        #expect(abs(up.velocity.y - level.velocity.y + up.velocity.z * 0.1) < 0.001)
    }

    @Test func nothingReachesTheCamera() {
        for behind in [CameraMode.chase.behind, CameraMode.far.behind] {
            let reach = RideParticles.reach(behind: behind)
            for surface in RoadSurface.allCases {
                for (rain, snowy) in [(PrecipitationKind.none, false), (.rain, false), (.none, true)] {
                    for speed in Self.speeds {
                        let kind = GroundPuffKind.on(surface, snowy: snowy, precipitation: rain, season: .summer, inTunnel: false)
                        var looks = Array(RideParticles.thrown(kind, surface: surface, precipitation: rain, inTunnel: false, speed: speed, grade: 0, isShoe: false, reach: reach).values)
                        looks.append(RideParticles.splash(speed: speed, grade: 0, isShoe: false, reach: reach)!)
                        for look in looks {
                            // Behind the wheel, with the longest life, the slowest and the largest; the wheel is half a metre behind the rider.
                            let back = (speed + look.velocity.z + look.speedSpread) * (look.life + look.lifeSpread) + look.box.z + look.size + look.sizeSpread
                            #expect(back < Float(behind) - 0.5 - 0.3)
                        }
                    }
                }
            }
        }
        #expect(RideParticles.behindVehicle(.carSpray, speed: 15, half: 0.75, near: 2) == nil)
        let near = RideParticles.behindVehicle(.carSpray, speed: 15, half: 0.75, near: 5), far = RideParticles.behindVehicle(.carSpray, speed: 15, half: 0.75, near: 20)
        #expect(near!.rate < far!.rate)
    }

    @Test func thereIsALimit() {
        var most: Float = 0
        for speed in Self.speeds {
            for shoe in [false, true] {
                for (surface, rain, snowy) in [(RoadSurface.asphalt, PrecipitationKind.rain, false), (.trail, .rain, false), (.gravel, .none, false), (.trail, .snow, true)] {
                    var looks = Array(thrown(surface, rain, snowy: snowy, speed: speed, shoe: shoe).values)
                    let splash = RideParticles.splash(speed: speed, grade: 0, isShoe: shoe, reach: Self.reach)!, fall = RideParticles.Fall(place: .zero, way: SIMD3(1, 0, 0), width: 5, strength: 1)
                    let water = RideParticles.atFall(fall, season: .summer, away: 20)!
                    looks += [splash, splash, water, water, RideParticles.behindVehicle(.carSpray, speed: 30, half: 1.1, near: 40)!]
                    let share = RideParticles.share(of: looks)
                    #expect(share > 0.2 && share <= 1 && looks.reduce(0) { $0 + $1.most } * share <= RideParticles.capacity * 1.001)
                    // (The rule for the bursts counts on it.)
                    for look in looks { #expect((look.burst?.count ?? 0) <= RideParticles.Burst.most) }
                    most = max(most, thrown(surface, rain, snowy: snowy, speed: speed).values.reduce(0) { $0 + $1.most })
                }
            }
        }
        // An ordinary ride is far below it.
        #expect(most < 500)
        #expect(RideParticles.kept(RideParticles.Kind.allCases).count == RideParticles.emitters && RideParticles.kept([.farDrops, .drops]) == [.drops, .farDrops])
    }

    @Test func fallsAreFoundOnSteepBrooks() {
        let route = SkyAndShoreTests.long
        // The ground rises to the north by 60 % east of 500 m, and hardly west of it.
        let height: (Double, Double) -> Double? = { east, north in 900 + (east > 500 ? 0.6 : 0.05) * north }
        let steep = OSMWaterway(width: 1.5, points: [SIMD2(700, 200), SIMD2(700, -50)]), flat = OSMWaterway(width: 1.5, points: [SIMD2(300, 200), SIMD2(300, -50)])
        let falls = RideParticles.falls([steep, flat, steep], route: route, from: 0, to: 1000, heightAt: height)
        #expect(falls.count >= 3 && falls.count <= 9)
        for fall in falls {
            let ground: Float = 900 - 0.6 * fall.place.z
            #expect(abs(fall.place.x - 700) < 0.1 && fall.way.z > 0.99 && fall.strength > 0)
            #expect(abs(fall.place.z) < 71 && fall.place.y > ground)
        }
        #expect(RideParticles.falls([OSMWaterway(width: 1.5, points: steep.points, isCovered: true)], route: route, from: 0, to: 1000, heightAt: height).isEmpty)
        #expect(RideParticles.falls([steep], route: route, from: 0, to: 300, heightAt: height).isEmpty && RideParticles.falls([steep], route: route, from: 0, to: 1000) { _, _ in nil }.isEmpty)
        #expect(RideParticles.atFall(falls[0], season: .winter, away: 20) == nil && RideParticles.atFall(falls[0], season: .summer, away: 200) == nil)
    }

    @Test func puddlesAreFoundInTheirMesh() {
        for surface in [RoadSurface.trail, .track, .mud] {
            var mesh = MeshData()
            func station(_ i: Int) -> RoadStation { RoadStation(center: SIMD3(Float(i) * 3, 5, 0), leftY: 5, rightY: 5, tangent: SIMD2(1, 0), halfWidth: 0.7) }
            for i in 0..<200 { PuddleMesh.add(surface: surface, from: station(i), to: station(i + 1), index: i, seed: 7, wet: true, into: &mesh) }
            let places = PuddleMesh.places(mesh)
            // (11 corners with three triangles each.)
            #expect(places.count == mesh.triangleCount / 33 && places.count > 50)
            for place in places {
                #expect(place.rim.count == 11 && place.contains(SIMD3(place.middle.x, 5, place.middle.y)))
                #expect(!place.contains(SIMD3(place.middle.x + 1.4, 5, place.middle.y)) && !place.contains(SIMD3(place.middle.x, 5, place.middle.y + 1.4)))
            }
        }
        #expect(PuddleMesh.places(MeshData()).isEmpty)
    }

    @Test func picturesEndInsideTheirSquare() {
        let size = RideParticles.pictureSize
        for picture in RideParticles.Picture.allCases {
            let pixels = RideParticles.pixels(picture)
            #expect(pixels.count == size * size * 4)
            for k in 0..<size { for n in [k, (size - 1) * size + k, k * size, k * size + size - 1] { #expect(pixels[n * 4 + 3] < 30) } }
            #expect(pixels[(size / 2 * size + size / 2) * 4 + 3] > 200)
            // The colour holds the alpha, in linear light.
            for k in 0..<size * size { #expect(abs(SunLight.linear(Float(pixels[k * 4]) / 255) - Float(pixels[k * 4 + 3]) / 255) < 0.012) }
        }
    }
}
