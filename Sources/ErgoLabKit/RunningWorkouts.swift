// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Treadmill workouts. Intensities are percentages of the rider's threshold speed (the speed they can hold for
/// about an hour); `incline` is the treadmill incline in percent. Like the cycling catalogue these are original
/// workouts written with a small DSL.
extension BuiltInWorkouts {

    // MARK: DSL

    private static func run(_ seconds: TimeInterval, _ pct: Double, incline: Double? = nil) -> Segment {
        Segment(duration: seconds, startIntensity: pct, inclinePercent: incline)
    }

    /// One kilometre, ending by distance. The nominal time (chart width, estimates) is that of the default threshold speed.
    private static func kilometre(_ pct: Double) -> Segment {
        run(0, pct).withDistance(1000, sport: .running, thresholdSpeedKmh: UserProfile().thresholdSpeedKmh)
    }

    /// Staircase of `stepSeconds` slices from `from` to `to` percent.
    private static func rampRun(_ seconds: TimeInterval, from: Double, to: Double, incline: Double? = nil,
                                stepSeconds: TimeInterval = 30) -> [Segment] {
        let n = max(Int(seconds / stepSeconds), 1)
        return (0..<n).map { i in
            let f = n == 1 ? 0 : Double(i) / Double(n - 1)
            return Segment(duration: seconds / Double(n), startIntensity: from + (to - from) * f, inclinePercent: incline)
        }
    }

    private static func times(_ n: Int, _ block: [Segment]) -> [Segment] {
        Array((0..<n).map { _ in block }.joined())
    }

    private static func join(_ parts: [Segment]...) -> [Segment] { Array(parts.joined()) }

    // MARK: Catalogue

    public static let running: [Workout] = [
        Workout(
            id: "run.fat30", title: "30-minute Fat Burn Jog",
            summary: "A relaxed jog in the fat-burning zone. You should be able to hold a conversation.",
            goal: .fatBurning, difficulty: 2,
            segments: join(rampRun(300, from: 50, to: 70), [run(1200, 70)], rampRun(300, from: 65, to: 45)),
            sport: .running),

        Workout(
            id: "run.hillwalk30", title: "30-minute Incline Walk",
            summary: "Brisk walking with climbs: low impact, high calorie burn. Hold the rails only if you must.",
            goal: .fatBurning, difficulty: 2,
            segments: join([run(300, 45)],
                           times(4, [run(180, 50, incline: 6), run(120, 50, incline: 1)]),
                           [run(300, 40)]),
            sport: .running),

        Workout(
            id: "run.easy45", title: "45-minute Easy Run",
            summary: "A steady aerobic run at an easy pace. Build your base without getting tired.",
            goal: .endurance, difficulty: 2,
            segments: join(rampRun(300, from: 60, to: 78), [run(2100, 78)], rampRun(300, from: 70, to: 50)),
            sport: .running),

        Workout(
            id: "run.long60", title: "60-minute Long Run",
            summary: "An hour at a comfortable pace with a slight incline to mimic the road.",
            goal: .endurance, difficulty: 3,
            segments: join(rampRun(300, from: 60, to: 80, incline: 1), [run(3000, 82, incline: 1)],
                           rampRun(300, from: 75, to: 50, incline: 1)),
            sport: .running),

        Workout(
            id: "run.tempo30", title: "30-minute Tempo Run",
            summary: "Fifteen minutes just below threshold speed: comfortably hard, and short sentences only.",
            goal: .threshold, difficulty: 4,
            segments: join(rampRun(480, from: 65, to: 82), [run(900, 96)], rampRun(420, from: 80, to: 55)),
            sport: .running),

        Workout(
            id: "run.cruise40", title: "40-minute Cruise Intervals",
            summary: "Four 6-minute efforts at threshold speed with short jog recoveries.",
            goal: .threshold, difficulty: 4,
            segments: join(rampRun(600, from: 60, to: 80), times(4, [run(360, 100), run(120, 65)]),
                           rampRun(300, from: 70, to: 50)),
            sport: .running),

        Workout(
            id: "run.hiit20", title: "20-minute Minute Repeats",
            summary: "Ten rounds of one minute fast, one minute easy. A big effect in little time.",
            goal: .hiit, difficulty: 4,
            segments: join(rampRun(300, from: 55, to: 75), times(10, [run(60, 115), run(60, 60)]),
                           rampRun(180, from: 60, to: 45)),
            sport: .running),

        Workout(
            id: "run.sprints25", title: "25-minute Treadmill Sprints",
            summary: "Eight 20-second sprints with long recoveries. Step to the side rails before changing speed.",
            goal: .hiit, difficulty: 4,
            segments: join(rampRun(420, from: 55, to: 78), times(8, [run(20, 130), run(100, 55)]),
                           rampRun(300, from: 60, to: 40)),
            sport: .running),

        Workout(
            id: "run.fartlek30", title: "30-minute Fartlek",
            summary: "Speed play: surges of different lengths mixed with easy running.",
            goal: .hiit, difficulty: 3,
            segments: join(rampRun(420, from: 55, to: 75),
                           [run(120, 100), run(90, 65), run(60, 108), run(90, 65), run(180, 98), run(120, 65),
                            run(45, 115), run(75, 62), run(60, 108), run(120, 60)],
                           rampRun(300, from: 60, to: 40)),
            sport: .running),

        Workout(
            id: "run.hills35", title: "35-minute Hill Repeats",
            summary: "Six 2-minute climbs at 6 % incline, each followed by an easy flat jog.",
            goal: .climbing, difficulty: 4,
            segments: join(rampRun(480, from: 60, to: 80), times(6, [run(120, 88, incline: 6), run(120, 62, incline: 1)]),
                           rampRun(300, from: 65, to: 45)),
            sport: .running),

        Workout(
            id: "run.incline40", title: "40-minute Incline Staircase",
            summary: "The incline rises by one percent every four minutes while the pace stays easy.",
            goal: .climbing, difficulty: 3,
            segments: join(rampRun(300, from: 55, to: 72),
                           (1...8).map { run(240, 76, incline: Double($0)) },
                           rampRun(300, from: 65, to: 45)),
            sport: .running),

        Workout(
            id: "run.recovery20", title: "20-minute Recovery Jog",
            summary: "Very easy running to loosen up tired legs the day after a hard session.",
            goal: .recovery, difficulty: 1,
            segments: join(rampRun(180, from: 45, to: 62), [run(840, 64)], rampRun(180, from: 60, to: 40)),
            sport: .running),

        // MARK: Newer additions

        Workout(
            id: "run.progressive35", title: "35-minute Progressive Run",
            summary: "Five 5-minute blocks, each a little faster than the one before. Finish at tempo, feeling strong.",
            goal: .endurance, difficulty: 3,
            segments: join(rampRun(300, from: 55, to: 70),
                           [run(300, 70), run(300, 76), run(300, 82), run(300, 88), run(300, 94)],
                           rampRun(300, from: 70, to: 45)),
            sport: .running),

        Workout(
            id: "run.negsplit50", title: "50-minute Negative Split Run",
            summary: "Twenty minutes steady, then twenty minutes faster. Run the second half quicker than the first.",
            goal: .endurance, difficulty: 3,
            segments: join(rampRun(300, from: 55, to: 72), [run(1200, 78), run(1200, 86)], rampRun(300, from: 75, to: 45)),
            sport: .running),

        Workout(
            id: "run.strides30", title: "30-minute Easy Run with Strides",
            summary: "An easy run finished with six 20-second strides: quick, relaxed and never a sprint.",
            goal: .endurance, difficulty: 2,
            segments: join(rampRun(300, from: 55, to: 70), [run(900, 70)],
                           times(6, [run(20, 115), run(70, 60)]), rampRun(60, from: 60, to: 45)),
            sport: .running),

        Workout(
            id: "run.mpace65", title: "65-minute Steady Pace Blocks",
            summary: "Three 15-minute blocks at a steady, marathon-like pace with 2 minutes of easy jogging between them.",
            goal: .endurance, difficulty: 4,
            segments: join(rampRun(600, from: 55, to: 75), times(3, [run(900, 84), run(120, 65)]),
                           rampRun(240, from: 65, to: 45)),
            sport: .running),

        Workout(
            id: "run.ladder40", title: "40-minute Interval Ladder",
            summary: "Climb a ladder of 5, 4, 3, 2 and 1 minutes, each faster than the last, with 90 seconds of jogging in between.",
            goal: .threshold, difficulty: 4,
            segments: join(rampRun(420, from: 55, to: 78),
                           [run(300, 92), run(90, 62), run(240, 96), run(90, 62), run(180, 100), run(90, 62),
                            run(120, 104), run(90, 62), run(60, 110), run(90, 62)],
                           rampRun(630, from: 65, to: 45)),
            sport: .running),

        Workout(
            id: "run.pickups25", title: "25-minute Pace Pickups",
            summary: "Five 90-second pickups to a brisk pace, each followed by 90 seconds of easy running.",
            goal: .hiit, difficulty: 3,
            segments: join(rampRun(360, from: 55, to: 75), times(5, [run(90, 108), run(90, 62)]),
                           rampRun(240, from: 62, to: 45)),
            sport: .running),

        Workout(
            id: "run.hillpyramid35", title: "35-minute Hill Pyramid",
            summary: "The incline climbs from 2 to 8 % and back down in 2 % steps, with a minute of flat jogging after each.",
            goal: .climbing, difficulty: 4,
            segments: join(rampRun(420, from: 55, to: 78),
                           [run(150, 85, incline: 2), run(60, 62, incline: 1), run(150, 85, incline: 4), run(60, 62, incline: 1),
                            run(150, 85, incline: 6), run(60, 62, incline: 1), run(150, 85, incline: 8), run(60, 62, incline: 1),
                            run(150, 85, incline: 6), run(60, 62, incline: 1), run(150, 85, incline: 4), run(60, 62, incline: 1),
                            run(150, 85, incline: 2), run(60, 62, incline: 1)],
                           rampRun(210, from: 65, to: 45)),
            sport: .running),

        Workout(
            id: "run.mountain45", title: "45-minute Mountain Hike",
            summary: "A power walk up a mountain: the incline rises to 10 % and comes back down. Low impact, high effort.",
            goal: .climbing, difficulty: 3,
            segments: join([run(420, 42, incline: 1)],
                           [run(300, 45, incline: 3), run(300, 45, incline: 5), run(300, 45, incline: 7), run(300, 45, incline: 9),
                            run(300, 45, incline: 10), run(300, 45, incline: 8), run(300, 45, incline: 5)],
                           [run(180, 40, incline: 1)]),
            sport: .running),

        Workout(
            id: "run.runwalk30", title: "30-minute Run and Walk",
            summary: "Six rounds of two minutes jogging and two minutes walking. A friendly way to build up running time.",
            goal: .fatBurning, difficulty: 1,
            segments: join([run(300, 45)], times(6, [run(120, 72), run(120, 45)]), [run(60, 40)]),
            sport: .running),

        // MARK: VO2 max sessions

        Workout(
            id: "run.norwegian4x4", title: "40-minute Norwegian 4 x 4",
            summary: "Four hard 4-minute efforts with 3 minutes of jogging between them. A classic way to raise your VO2 max.",
            goal: .hiit, difficulty: 4,
            segments: join(rampRun(600, from: 55, to: 75), times(3, [run(240, 106), run(180, 62)]), [run(240, 106)],
                           rampRun(300, from: 60, to: 45)),
            sport: .running),

        Workout(
            id: "run.long4x8", title: "53-minute 4 x 8 Minutes",
            summary: "Four long efforts just above threshold speed with 2 minutes of jogging between them. Pace the first one with care.",
            goal: .hiit, difficulty: 5,
            segments: join(rampRun(600, from: 55, to: 75), times(3, [run(480, 101), run(120, 62)]), [run(480, 101)],
                           rampRun(300, from: 60, to: 45)),
            sport: .running),

        Workout(
            id: "run.thirty30", title: "35-minute 30/30s",
            summary: "Twenty rounds of 30 seconds fast and 30 seconds easy: a lot of hard running in short, manageable pieces.",
            goal: .hiit, difficulty: 4,
            segments: join(rampRun(600, from: 55, to: 75), times(20, [run(30, 115), run(30, 60)]),
                           rampRun(300, from: 60, to: 45)),
            sport: .running),

        Workout(
            id: "run.km5x1", title: "5 x 1 km Repeats",
            summary: "Five kilometres at about your 5K race pace, with 2 minutes of jogging between them. Each repeat ends by distance.",
            goal: .hiit, difficulty: 4,
            segments: join(rampRun(600, from: 55, to: 75), times(4, [kilometre(106), run(120, 62)]), [kilometre(106)],
                           rampRun(300, from: 60, to: 45)),
            sport: .running),

        Workout(
            id: "run.six3", title: "43-minute 6 x 3 Minutes",
            summary: "Six hard 3-minute efforts with 2 minutes of jogging between them.",
            goal: .hiit, difficulty: 4,
            segments: join(rampRun(600, from: 55, to: 75), times(5, [run(180, 108), run(120, 62)]), [run(180, 108)],
                           rampRun(300, from: 60, to: 45)),
            sport: .running),

        Workout(
            id: "run.hillreps43", title: "43-minute Short Hill Reps",
            summary: "Eight 90-second climbs at 6 % incline. After each one, jog for 2 minutes on the flat, as if going back down.",
            goal: .climbing, difficulty: 4,
            segments: join(rampRun(600, from: 55, to: 75), times(8, [run(90, 95, incline: 6), run(120, 60)]),
                           rampRun(300, from: 60, to: 45)),
            sport: .running),
    ]

    /// One open-ended free segment (60 min cap): the rider sets speed and incline on the buttons.
    public static let freeRun = Workout(
        id: "free.run", title: "60-minute Free Run", summary: "Run at your own pace and set speed and incline yourself.",
        goal: .endurance, difficulty: 1,
        segments: [Segment(duration: 3600, startIntensity: 60, mode: .free)], sport: .running)

    /// Cycling and running together.
    /// Both catalogues, built once.
    public static let everything: [Workout] = all + running

    public static func workouts(for goal: WorkoutGoal, sport: Sport) -> [Workout] {
        (sport == .running ? running : all).filter { $0.goal == goal }
    }

    /// The categories shown on Discovery for a sport.
    public static func browsableGoals(for sport: Sport) -> [WorkoutGoal] {
        sport == .running ? [.fatBurning, .endurance, .threshold, .climbing, .hiit, .recovery] : WorkoutGoal.browsable
    }
}
