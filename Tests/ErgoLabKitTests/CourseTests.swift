// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Testing
import Foundation
@testable import ErgoLabKit

@Suite struct CourseMathTests {
    /// A straight route going north, `metres` long, climbing `climb` metres in total.
    private func route(metres: Double, climb: Double, pieces: Int = 10) -> [GeoPoint] {
        (0...pieces).map { i in
            let t = Double(i) / Double(pieces)
            return GeoPoint(latitude: 47 + metres * t / 111_195, longitude: 11, elevation: 500 + climb * t)
        }
    }

    @Test func distanceIsRoughlyRight() {
        let d = CourseMath.distance(GeoPoint(latitude: 47, longitude: 11), GeoPoint(latitude: 47.001, longitude: 11))
        #expect(abs(d - 111.2) < 0.5)
    }

    @Test func resamplingKeepsLengthAndInterpolatesHeight() {
        let points = CourseMath.resample(route(metres: 1000, climb: 50), spacing: 100)
        #expect(points.count == 11)
        #expect(abs(CourseMath.totalDistance(points) - 1000) < 2)
        #expect(abs((points[5].elevation ?? 0) - 525) < 0.5)
    }

    @Test func statsOfASteadyClimb() {
        let stats = CourseMath.stats(route(metres: 2000, climb: 100))
        #expect(abs(stats.distanceMeters - 2000) < 3)
        #expect(abs(stats.ascentMeters - 100) < 5)
        #expect(stats.descentMeters < 1)
        #expect(abs(stats.steepestClimbPercent - 5) < 0.5)
        #expect(stats.hasElevation)
    }

    @Test func noElevationMeansFlat() {
        let flat = route(metres: 1000, climb: 0).map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }
        let stats = CourseMath.stats(flat)
        #expect(!stats.hasElevation)
        #expect(stats.ascentMeters == 0)
        #expect(CourseWorkout.steps(points: flat).allSatisfy { $0.gradePercent == 0 })
    }
}

@Suite struct CourseWorkoutTests {
    private func hill(metres: Double, climb: Double) -> [GeoPoint] {
        (0...20).map { i in
            let t = Double(i) / 20
            return GeoPoint(latitude: 47 + metres * t / 111_195, longitude: 11, elevation: 300 + climb * t)
        }
    }

    @Test func runningFollowsTheGradeWithIncline() {
        let flat = CourseWorkout.workout(id: "c", title: "t", points: hill(metres: 3000, climb: 0), sport: .running,
                                         settings: CourseSettings(), ftp: 200, thresholdSpeedKmh: 10, weightKg: 70)
        let steep = CourseWorkout.workout(id: "c", title: "t", points: hill(metres: 3000, climb: 150), sport: .running,
                                          settings: CourseSettings(), ftp: 200, thresholdSpeedKmh: 10, weightKg: 70)
        #expect(flat.segments.count == 1)
        #expect(flat.segments[0].inclinePercent == 0)
        #expect(steep.segments.allSatisfy { abs(($0.inclinePercent ?? 0) - 5) < 1 })
        // 80 % of 10 km/h = 8 km/h: 3 km take 22.5 minutes.
        #expect(abs(steep.totalDuration - 1350) < 5)
        #expect(steep.sport == .running)
    }

    @Test func inclineStaysWithinTreadmillLimits() {
        let wall = CourseWorkout.workout(id: "c", title: "t", points: hill(metres: 500, climb: 400), sport: .running,
                                         settings: CourseSettings(), ftp: 200, thresholdSpeedKmh: 10, weightKg: 70)
        #expect(wall.segments.allSatisfy { ($0.inclinePercent ?? 0) <= WorkoutValidation.inclineRange.upperBound })
    }

    @Test func bikePowerRisesOnClimbsAndFallsOnDescents() {
        let settings = CourseSettings()
        let flat = CourseWorkout.bikeWatts(gradePercent: 0, settings: settings, ftp: 200, weightKg: 75)
        let climb = CourseWorkout.bikeWatts(gradePercent: 3, settings: settings, ftp: 200, weightKg: 75)
        let descent = CourseWorkout.bikeWatts(gradePercent: -4, settings: settings, ftp: 200, weightKg: 75)
        #expect(flat == 140)                       // 70 % of 200 W
        #expect(climb > flat)
        #expect(descent < flat)
        #expect(descent >= 60)                     // never below 30 % of FTP
        #expect(CourseWorkout.bikeWatts(gradePercent: 15, settings: settings, ftp: 200, weightKg: 75) == 220)   // capped at 110 %
    }

    @Test func bikeCourseBecomesPowerSegments() {
        let ride = CourseWorkout.workout(id: "c", title: "t", points: hill(metres: 5000, climb: 200), sport: .cycling,
                                         settings: CourseSettings(), ftp: 200, thresholdSpeedKmh: 10, weightKg: 75)
        #expect(ride.sport == .cycling)
        #expect(ride.segments.allSatisfy { $0.startIntensity >= 30 && $0.startIntensity <= 110 })
        #expect(ride.segments.allSatisfy { abs(($0.inclinePercent ?? -99) - 4) < 1 })       // 200 m over 5 km, the grade rides along
        let flatRide = CourseWorkout.workout(id: "c", title: "t", points: hill(metres: 5000, climb: 0), sport: .cycling,
                                             settings: CourseSettings(), ftp: 200, thresholdSpeedKmh: 10, weightKg: 75)
        #expect(flatRide.segments.count == 1 && flatRide.segments[0].startIntensity == 70)
        #expect(abs(flatRide.totalDuration - 720) < 3)       // 5 km at 25 km/h
        #expect(ride.segments[0].startIntensity > flatRide.segments[0].startIntensity)
    }

    @Test func everySegmentIsLongEnough() {
        let wiggly = (0...400).map { i in
            GeoPoint(latitude: 47 + Double(i) * 0.0004, longitude: 11, elevation: 300 + (i % 2 == 0 ? 0 : 6))
        }
        let w = CourseWorkout.workout(id: "c", title: "t", points: wiggly, sport: .running, settings: CourseSettings(),
                                      ftp: 200, thresholdSpeedKmh: 10, weightKg: 70)
        #expect(w.segments.allSatisfy { $0.duration >= WorkoutValidation.minSegmentSeconds })
    }
}

@Suite struct CourseImportTests {
    @Test func gpxTrackIsRead() throws {
        let gpx = """
        <?xml version="1.0"?><gpx version="1.1"><metadata><name>Morning</name></metadata>
        <trk><name>Hill</name><trkseg>
        <trkpt lat="47.0" lon="11.0"><ele>500.5</ele></trkpt>
        <trkpt lat="47.001" lon="11.0"><ele>505</ele></trkpt>
        <trkpt lat="47.002" lon="11.0"></trkpt>
        </trkseg></trk></gpx>
        """
        let route = try #require(GpxDecoder.decode(Data(gpx.utf8)))
        #expect(route.name == "Morning")
        #expect(route.points.count == 3)
        #expect(route.points[0] == GeoPoint(latitude: 47, longitude: 11, elevation: 500.5))
        #expect(route.points[2].elevation == nil)
    }

    @Test func gpxWithRoutePointsAndGarbage() {
        let rte = #"<gpx><rte><rtept lat="1" lon="2"/><rtept lat="1.1" lon="2"/></rte></gpx>"#
        #expect(GpxDecoder.decode(Data(rte.utf8))?.points.count == 2)
        #expect(GpxDecoder.decode(Data("not xml".utf8)) == nil)
        #expect(GpxDecoder.decode(Data(#"<gpx><trk><trkseg><trkpt lat="1" lon="2"/></trkseg></trk></gpx>"#.utf8)) == nil)
    }

    @Test func elevationRequestsAreChunkedAndParsed() throws {
        let points = (0..<250).map { GeoPoint(latitude: 47 + Double($0) * 0.0001, longitude: 11) }
        let urls = ElevationLookup.requests(for: points)
        #expect(urls.count == 3)
        let first = try #require(URLComponents(url: urls[0], resolvingAgainstBaseURL: false))
        #expect(first.queryItems?.first { $0.name == "latitude" }?.value?.split(separator: ",").count == 100)
        #expect(ElevationLookup.parse(Data(#"{"elevation":[38.0,35.5]}"#.utf8)) == [38, 35.5])
        #expect(ElevationLookup.parse(Data(#"{"error":true}"#.utf8)) == nil)
    }

    @Test func answersAreAppliedInOrderOrRejected() {
        let points = [GeoPoint(latitude: 1, longitude: 1), GeoPoint(latitude: 2, longitude: 1)]
        let ok = ElevationLookup.apply(answers: [Data(#"{"elevation":[10,20]}"#.utf8)], to: points)
        #expect(ok?.map(\.elevation) == [10, 20])
        #expect(ElevationLookup.apply(answers: [Data(#"{"elevation":[10]}"#.utf8)], to: points) == nil)
    }

    @Test func routeKeepsItsShapeAndGetsInterpolatedHeights() {
        let route = (0...10).map { GeoPoint(latitude: 47 + Double($0) * 0.0009, longitude: 11) }          // about 1 km
        let samples = [GeoPoint(latitude: 47, longitude: 11, elevation: 100),
                       GeoPoint(latitude: 47.009, longitude: 11, elevation: 200)]
        let result = ElevationLookup.withElevations(route: route, samples: samples)
        #expect(result.count == 11)
        #expect(result.map(\.latitude) == route.map(\.latitude))
        #expect(abs((result[5].elevation ?? 0) - 150) < 1)
        #expect(abs((result[10].elevation ?? 0) - 200) < 1)
    }
}

@Suite struct DistanceCourseTests {
    private func workout() -> Workout {
        Workout(id: "d", title: "d", summary: "", goal: .endurance, difficulty: 1, segments: [
            Segment(duration: 100, startIntensity: 60, distanceMeters: 1000),
            Segment(duration: 50, startIntensity: 80, distanceMeters: 500)
        ], sport: .cycling)
    }

    private func route(metres: Double) -> [GeoPoint] {
        (0...10).map { GeoPoint(latitude: 47 + metres * Double($0) / 10 / 111_195, longitude: 11, elevation: 500) }
    }

    @Test func distanceBasedNeedsEverySegmentLength() {
        #expect(workout().isDistanceBased)
        #expect(workout().totalDistance == 1500)
        var mixed = workout()
        mixed.segments[1].distanceMeters = nil
        #expect(!mixed.isDistanceBased)
    }

    @Test func segmentDistanceSurvivesCodingAndOldFilesDecode() throws {
        let data = try JSONEncoder().encode(Segment(duration: 10, startIntensity: 50, distanceMeters: 42))
        #expect(try JSONDecoder().decode(Segment.self, from: data).distanceMeters == 42)
        let old = #"{"duration":10,"startPercentFTP":50,"endPercentFTP":50,"mode":"targeted"}"#
        #expect(try JSONDecoder().decode(Segment.self, from: Data(old.utf8)).distanceMeters == nil)
    }

    @Test func engineAdvancesWithMetres() {
        var engine = WorkoutEngine(workout: workout(), ftp: 200)
        let entered = engine.advance(byMeters: 500)
        #expect(!entered)
        #expect(abs(engine.elapsed - 50) < 0.001)
        #expect(abs(engine.distanceElapsed - 500) < 0.001)
        let crossed = engine.advance(byMeters: 600)
        #expect(crossed)
        #expect(engine.state.segmentIndex == 1)
        #expect(abs(engine.distanceElapsed - 1100) < 0.001)
        #expect(abs((engine.state.distanceRemaining ?? 0) - 400) < 0.001)
    }

    @Test func engineFinishesAtTheEndAndIgnoresStandingStill() {
        var engine = WorkoutEngine(workout: workout(), ftp: 200)
        let moved = engine.advance(byMeters: 0)
        #expect(!moved)
        #expect(engine.elapsed == 0)
        _ = engine.advance(byMeters: 5000)
        #expect(engine.isFinished)
        #expect(engine.distanceElapsed == 1500)
    }

    @Test func manyMetresInOneStepCrossSeveralSegments() {
        var engine = WorkoutEngine(workout: workout(), ftp: 200)
        let crossedMany = engine.advance(byMeters: 1400)
        #expect(crossedMany)
        #expect(abs(engine.distanceElapsed - 1400) < 0.001)
    }

    @Test func courseSegmentsAddUpToTheRoute() {
        let points = route(metres: 3000)
        let workout = CourseWorkout.workout(id: "c", title: "c", points: points, sport: .cycling, settings: CourseSettings(),
                                            ftp: 200, thresholdSpeedKmh: 10, weightKg: 75)
        #expect(workout.isDistanceBased)
        #expect(abs(workout.totalDistance - CourseMath.totalDistance(points)) < 5)
    }

    @Test func trackFindsThePositionAlongTheRoute() {
        let points = route(metres: 1000)
        let track = CourseTrack(points: points)
        #expect(abs(track.totalMeters - 1000) < 2)
        let middle = track.coordinate(at: 500)
        #expect(abs(CourseMath.distance(points[0], middle!) - 500) < 2)
        #expect(track.coordinate(at: -5) == points.first)
        #expect(track.coordinate(at: 99_999) == points.last)
        let covered = track.covered(upTo: 250)
        #expect(abs(CourseMath.totalDistance(covered) - 250) < 2)
    }
}

@Suite struct BuiltInCourseTests {
    @Test func everyCourseIsWellFormedAndInAustria() {
        let ids = BuiltInCourses.all.map(\.id)
        #expect(Set(ids).count == ids.count)
        for course in BuiltInCourses.all {
            #expect(course.waypoints.count >= 2, "\(course.id)")
            for point in course.waypoints {
                #expect((46.3...49.1).contains(point.latitude) && (9.5...17.2).contains(point.longitude), "\(course.id)")
            }
            // Waypoints are a few kilometres apart at most; a typo would show as a jump of hundreds of kilometres.
            for (a, b) in zip(course.waypoints, course.waypoints.dropFirst()) {
                #expect(CourseMath.distance(a, b) < 40_000, "\(course.id)")
            }
        }
    }

    @Test func bothSportsHaveCourses() {
        #expect(BuiltInCourses.courses(for: .cycling).count >= 5)
        #expect(BuiltInCourses.courses(for: .running).count >= 5)
    }
}

@Suite struct ElevationSamplingTests {
    @Test func aLongRouteStaysWithinTheFreeLimits() {
        // 80 km north: 1 km pieces.
        let route = (0...80).map { GeoPoint(latitude: 47 + Double($0) * 1000 / 111_195, longitude: 11) }
        let samples = ElevationLookup.samplePoints(for: route)
        #expect(samples.count <= 310)
        #expect(samples.count > 250)
    }

    @Test func aShortRouteIsSampledEvery150Metres() {
        let route = (0...10).map { GeoPoint(latitude: 47 + Double($0) * 300 / 111_195, longitude: 11) }   // 3 km
        let samples = ElevationLookup.samplePoints(for: route)
        #expect(abs(samples.count - 21) <= 1)
    }
}

@Suite struct ElevationSettingsTests {
    private let point = [GeoPoint(latitude: 47, longitude: 11)]

    @Test func defaultsUseTheFreeServiceWithoutKey() throws {
        let url = try #require(ElevationLookup.requests(for: point).first)
        #expect(url.host == "api.open-meteo.com")
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "apikey" } == false)
    }

    @Test func paidServiceAddsTheKey() throws {
        var s = ElevationSettings()
        s.service = .openMeteoKey
        let url = try #require(ElevationLookup.requests(for: point, settings: s, apiKey: "abc").first)
        #expect(url.host == "customer-api.open-meteo.com")
        #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "apikey" }?.value == "abc")
    }

    @Test func customAddressNeedsHttps() throws {
        var s = ElevationSettings()
        s.service = .custom
        s.customURL = "http://example.com/elevation"
        #expect(s.endpoint == nil)
        #expect(ElevationLookup.requests(for: point, settings: s).isEmpty)
        s.customURL = " https://example.com/v1/elevation "
        #expect(s.normalized.endpoint == "https://example.com/v1/elevation")
        let url = try #require(ElevationLookup.requests(for: point, settings: s.normalized).first)
        #expect(url.host == "example.com")
    }

    @Test func detailIsClampedAndDrivesTheSampling() {
        var s = ElevationSettings()
        s.spacingMeters = 1
        s.maxPoints = 99_999
        #expect(s.normalized.spacingMeters == 50)
        #expect(s.normalized.maxPoints == 1000)
        let route = (0...30).map { GeoPoint(latitude: 47 + Double($0) * 1000 / 111_195, longitude: 11) }   // 30 km
        s.spacingMeters = 500
        s.maxPoints = 1000
        let coarse = ElevationLookup.samplePoints(for: route, settings: s.normalized)
        #expect(abs(coarse.count - 61) <= 1)
    }

    @Test func savedSettingsRoundTripAndOldDataKeepsDefaults() {
        var s = ElevationSettings()
        s.service = .custom
        s.spacingMeters = 200
        #expect(ElevationSettings.load(from: s.encoded()) == s)
        #expect(ElevationSettings.load(from: Data(#"{"service":"openMeteoKey"}"#.utf8)).maxPoints == 300)
        #expect(ElevationSettings.load(from: nil) == ElevationSettings())
    }
}

@Suite struct OpenTopoDataTests {
    @Test func requestUsesTheDatasetAndPipeSeparatedLocations() throws {
        var s = ElevationSettings()
        s.service = .openTopoData
        s.dataset = .eudem25m
        let points = [GeoPoint(latitude: 47.0842, longitude: 12.8411), GeoPoint(latitude: 47.1, longitude: 12.9)]
        let url = try #require(ElevationLookup.requests(for: points, settings: s).first)
        #expect(url.host == "api.opentopodata.org")
        #expect(url.path == "/v1/eudem25m")
        let locations = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "locations" }?.value
        #expect(locations == "47.08420,12.84110|47.10000,12.90000")
        #expect(s.secondsBetweenRequests > 1)
    }

    @Test func answersInBothFormatsAreRead() {
        #expect(ElevationLookup.parse(Data(#"{"results":[{"elevation":2500.5,"location":{"lat":1,"lng":2},"dataset":"eudem25m"},{"elevation":10}],"status":"OK"}"#.utf8)) == [2500.5, 10])
        #expect(ElevationLookup.parse(Data(#"{"results":[{"elevation":null},{"elevation":10}],"status":"OK"}"#.utf8)) == nil)
        #expect(ElevationLookup.parse(Data(#"{"elevation":[1,2]}"#.utf8)) == [1, 2])
    }

    @Test func cachesOfDifferentSourcesAreSeparate() {
        var a = ElevationSettings(), b = ElevationSettings()
        a.service = .openTopoData; b.service = .openTopoData
        b.dataset = .mapzen
        #expect(a.cacheTag != b.cacheTag)
        #expect(a.cacheTag != ElevationSettings().cacheTag)
    }
}

@Suite struct ToneSynthTests {
    @Test func tonesHaveTheRightLengthAndStayInRange() {
        for (notes, seconds) in [(ToneSynth.tick, 0.12), (ToneSynth.go, 0.83), (ToneSynth.finish, 1.3)] {
            let samples = ToneSynth.samples(for: notes)
            #expect(abs(Double(samples.count) / ToneSynth.sampleRate - seconds) < 0.01)
            #expect(samples.allSatisfy { abs($0) <= 0.9001 })
            #expect(samples.contains { abs($0) > 0.3 })
        }
    }

    @Test func soundsStartAndEndSoftly() {
        let samples = ToneSynth.samples(for: ToneSynth.go)
        #expect(abs(samples.first ?? 1) < 0.05)
        #expect(abs(samples.last ?? 1) < 0.01)
    }

    @Test func emptyGivesNothing() { #expect(ToneSynth.samples(for: []).isEmpty) }
}

@Suite struct MixedSegmentTests {
    /// 60 s warm-up (time), a 1 km block (nominal 200 s), 30 s cool-down (time).
    private func workout(sport: Sport = .cycling) -> Workout {
        Workout(id: "m", title: "m", summary: "", goal: .endurance, difficulty: 1, segments: [
            Segment(duration: 60, startIntensity: 50),
            Segment(duration: 200, startIntensity: 80, distanceMeters: 1000),
            Segment(duration: 30, startIntensity: 40)
        ], sport: sport)
    }

    @Test func timeSegmentsFollowTheClockAndDistanceSegmentsTheMetres() {
        var engine = WorkoutEngine(workout: workout(), ftp: 200)
        let step1 = engine.advance(by: 30, meters: 999)
        #expect(!step1)              // metres do not count in a time segment
        #expect(abs(engine.elapsed - 30) < 0.001)
        let step2 = engine.advance(by: 30, meters: 0)
        #expect(step2)                 // enters the distance segment
        #expect(engine.state.segmentIndex == 1)
        let step3 = engine.advance(by: 50, meters: 0)
        #expect(!step3)                // time does not count in a distance segment
        #expect(abs(engine.elapsed - 60) < 0.001)
        let step4 = engine.advance(by: 1, meters: 250)
        #expect(!step4)
        #expect(abs((engine.state.segmentDistanceRemaining ?? 0) - 750) < 0.001)
        #expect(abs(engine.state.elapsed - 110) < 0.001)           // a quarter of the nominal 200 s
    }

    @Test func aStepThatEndsADistanceSegmentPassesTheRestOnInTheSameKind() {
        var engine = WorkoutEngine(workout: workout(), ftp: 200)
        engine.advance(by: 60, meters: 0)
        // 4 s step at 300 m/s-ish: 1,200 m in 4 s; the first 1,000 m (3.33 s) finish the block, 0.67 s go into the cool-down.
        let step5 = engine.advance(by: 4, meters: 1200)
        #expect(step5)
        #expect(engine.state.segmentIndex == 2)
        #expect(abs(engine.state.segmentElapsed - 4.0 / 6) < 0.01)
    }

    @Test func aTimeSegmentEndingPassesTheRestOfTheMetresOn() {
        var engine = WorkoutEngine(workout: workout(), ftp: 200)
        // 2 s step with 20 m: the warm-up has 1 s left, so half the step (10 m) goes into the block.
        engine.advance(by: 59, meters: 0)
        let step6 = engine.advance(by: 2, meters: 20)
        #expect(step6)
        #expect(engine.state.segmentIndex == 1)
        #expect(abs((engine.state.segmentDistanceElapsed ?? 0) - 10) < 0.01)
    }

    @Test func theWorkoutEndsAfterTheLastSegmentOfEitherKind() {
        var engine = WorkoutEngine(workout: workout(), ftp: 200)
        engine.advance(by: 60, meters: 0)
        engine.advance(by: 0, meters: 1000)
        #expect(engine.state.segmentIndex == 2)
        engine.advance(by: 30, meters: 0)
        #expect(engine.isFinished)
    }

    @Test func upcomingUsesTheSpeedInADistanceSegment() {
        var engine = WorkoutEngine(workout: workout(), ftp: 200)
        engine.advance(by: 60, meters: 0)
        engine.advance(by: 0, meters: 900)                         // 100 m left
        #expect(engine.upcoming(within: 5, speedMetersPerSecond: nil) == nil)
        #expect(engine.upcoming(within: 5, speedMetersPerSecond: 40) != nil)   // 2.5 s away
        #expect(engine.upcoming(within: 5, speedMetersPerSecond: 10) == nil)   // 10 s away
    }

    @Test func aWorkoutWithSomeDistanceSegmentsIsNotWhollyDistanceBased() {
        #expect(workout().hasDistanceSegments)
        #expect(!workout().isDistanceBased)
    }

    @Test func nominalPaceGivesTheTimeAtThePlannedSpeed() {
        let run = Segment(duration: 60, startIntensity: 100)
        #expect(NominalPace.speedKmh(of: run, sport: .running, thresholdSpeedKmh: 10) == 10)
        #expect(NominalPace.seconds(forMeters: 1000, segment: run, sport: .running, thresholdSpeedKmh: 10) == 360)
        let bike = Segment(duration: 60, startIntensity: 70)
        #expect(abs(NominalPace.speedKmh(of: bike, sport: .cycling, thresholdSpeedKmh: 10) - 25) < 0.001)
        let hard = Segment(duration: 60, startIntensity: 560)
        #expect(NominalPace.speedKmh(of: hard, sport: .cycling, thresholdSpeedKmh: 10) == 45)    // limited
        let converted = run.withDistance(2000, sport: .running, thresholdSpeedKmh: 10)
        #expect(converted.distanceMeters == 2000 && converted.duration == 720)
        #expect(NominalPace.meters(forSeconds: 360, segment: run, sport: .running, thresholdSpeedKmh: 10, step: 100) == 1000)
    }

    @Test func validationAndTableUnderstandDistanceSegments() {
        let tiny = Segment(duration: 10, startIntensity: 80, distanceMeters: 20)
        #expect(WorkoutValidation.issues(title: "x", segments: [tiny]).contains { $0.contains("metres") })
        #expect(SegmentTable.distanceText(400) == "400 m")
        #expect(SegmentTable.distanceText(1000) == "1 km")
        #expect(SegmentTable.distanceText(1250) == "1.25 km")
        #expect(SegmentTable.distanceText(10_500) == "10.5 km")
        let rows = SegmentTable.rows(for: workout(), ftp: 200, thresholdSpeedKmh: 10)
        #expect(rows.map(\.duration) == ["1:00", "1 km", "0:30"])
        let entries = SegmentTable.entries(for: [.loop(count: 3, items: [.segment(Segment(duration: 100, startIntensity: 80, distanceMeters: 500))])],
                                           sport: .cycling, ftp: 200, thresholdSpeedKmh: 10)
        if case .loop(_, _, let total, _) = entries[0] { #expect(total == "1.5 km") } else { Issue.record("expected a loop") }
    }
}
