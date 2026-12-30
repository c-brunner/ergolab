// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import Foundation

/// Starter catalog, written with a tiny DSL so adding a workout is ~10 lines.
/// Titles and descriptions are written for this project. The effort tables are too, except those of seven workouts, which
/// follow another app's charts (listed in `Plans/release-rights-review.md`). No titles or texts of another app.
public enum BuiltInWorkouts {

    // MARK: DSL

    private static func steady(_ seconds: TimeInterval, _ pct: Double, cadence: Int? = nil) -> Segment {
        Segment(duration: seconds, startIntensity: pct, cadenceTarget: cadence)
    }

    /// Smooth staircase from `from` to `to` in `stepSeconds` slices.
    private static func ramp(_ seconds: TimeInterval, from: Double, to: Double, stepSeconds: TimeInterval = 30) -> [Segment] {
        let n = max(Int(seconds / stepSeconds), 1)
        return (0..<n).map { i in
            let f = n == 1 ? 0 : Double(i) / Double(n - 1)
            return Segment(duration: seconds / Double(n), startIntensity: from + (to - from) * f)
        }
    }

    private static func repeatBlock(_ times: Int, _ block: [Segment]) -> [Segment] {
        Array((0..<times).map { _ in block }.joined())
    }

    /// Concatenates parts. Used by the newer workouts instead of long `+` chains, which are slow to type-check.
    private static func plan(_ parts: [Segment]...) -> [Segment] {
        Array(parts.joined())
    }

    /// Slices of `seconds` each at the given percentages.
    private static func steps(_ percents: [Double], seconds: TimeInterval = 30) -> [Segment] {
        percents.map { Segment(duration: seconds, startIntensity: $0) }
    }

    /// 35-minute pyramid: intervals of 70, 80, 90, 100, 110, 120 % getting shorter, then back down, 45 s apart.
    private static func pyramidIntervals() -> [Segment] {
        let up: [(TimeInterval, Double)] = [(180, 70), (120, 80), (60, 90), (45, 100), (30, 110), (20, 120)]
        var out: [Segment] = []
        for (i, p) in (up + up.reversed()).enumerated() {
            if i > 0 { out.append(steady(45, 55)) }
            out.append(steady(p.0, p.1))
        }
        return out
    }

    // MARK: Catalog

    public static let all: [Workout] = [
        Workout(
            id: "fat.steady45", title: "45-minute Steady Fat Burn",
            summary: "A long, comfortable aerobic ride. Keep the pace conversational.",
            goal: .fatBurning, difficulty: 2,
            segments: ramp(300, from: 45, to: 65) + [steady(2100, 66)] + ramp(300, from: 60, to: 40)),

        Workout(
            id: "fat.spinup30", title: "30-minute Easy Legs",
            summary: "Half an hour of light pedalling. Finish feeling fresher than you started.",
            goal: .recovery, difficulty: 2,
            segments: ramp(300, from: 45, to: 62) + [steady(1200, 62)] + ramp(300, from: 55, to: 35)),

        Workout(
            id: "end.tempo30", title: "30-minute Tempo Blocks",
            summary: "Three 6-minute tempo blocks with short recoveries.",
            goal: .endurance, difficulty: 3,
            segments: ramp(240, from: 50, to: 70)
                + repeatBlock(3, [steady(360, 85), steady(120, 55)])
                + ramp(120, from: 50, to: 35)),

        Workout(
            id: "str.sprints20", title: "20-minute Sprint Intervals",
            summary: "Six all-out 30-second sprints with long recoveries.",
            goal: .hiit, difficulty: 4,
            segments: ramp(300, from: 50, to: 70)
                + repeatBlock(6, [steady(30, 125), steady(90, 50)])
                + ramp(180, from: 50, to: 35)),

        // MARK: Mixed

        Workout(
            id: "cad.wake30", title: "30-minute Cadence Switchbacks",
            summary: "Rhythm work at a high cadence: four quick 15-second bursts, then three firm 3-minute pushes with as much time to recover.",
            goal: .cadence, difficulty: 3,
            segments: plan(steps([55, 57, 58, 60, 62, 65, 67, 70, 72, 75]),
                           repeatBlock(4, [steady(15, 115, cadence: 100), steady(45, 75, cadence: 100)]),
                           repeatBlock(3, [steady(180, 95), steady(180, 55)]),
                           steps([50, 45, 40], seconds: 60))),

        Workout(
            id: "fat.continuous45", title: "45-minute Steady Thirds",
            summary: "Four blocks of seven and a half minutes at one constant aerobic effort, with 2 minutes easy between them.",
            goal: .fatBurning, difficulty: 2,
            segments: plan(steps([50, 55, 60, 65, 70, 75]),
                           [steady(15, 100), steady(60, 50), steady(15, 100), steady(60, 50)],
                           repeatBlock(3, [steady(450, 75), steady(120, 50)]),
                           [steady(450, 75), steady(210, 50)])),

        Workout(
            id: "str.sprint15", title: "15-minute Power Punches",
            summary: "Ten 15-second sprints, each one harder than the last, with 30 seconds to catch your breath.",
            goal: .strength, difficulty: 5,
            segments: plan(steps([50, 55, 60, 65, 70, 75, 80, 85]),
                           [steady(60, 55)],
                           Array((0..<10).map { [steady(15, 105 + 10 * Double($0)), steady(30, 55)] }.joined()),
                           [steady(150, 50)])),

        Workout(
            id: "end.pyramid35", title: "35-minute Cresting Waves",
            summary: "Efforts rise from 70 to 120 % of your FTP while they shrink from 3 minutes to 20 seconds. Then the same way back.",
            goal: .endurance, difficulty: 3,
            segments: plan(steps([35, 40, 45, 50]), steps([55, 60, 65, 70], seconds: 45),
                           [steady(90, 55)], pyramidIntervals(),
                           [steady(45, 55), steady(45, 60), steady(45, 55), steady(50, 50), steady(60, 45), steady(60, 40)])),

        Workout(
            id: "hiit.challenge30", title: "30-minute Falling Reps",
            summary: "Fifteen rounds of 30 seconds steady, 20 seconds quicker and 10 seconds hard, split into three sets of five.",
            goal: .hiit, difficulty: 3,
            segments: plan(steps([35, 40, 45, 50]), steps([55, 60, 65, 70], seconds: 45), [steady(60, 55)],
                           repeatBlock(5, [steady(30, 75), steady(20, 85), steady(10, 120)]), [steady(150, 55)],
                           repeatBlock(5, [steady(30, 75), steady(20, 85), steady(10, 120)]), [steady(150, 55)],
                           repeatBlock(5, [steady(30, 75), steady(20, 85), steady(10, 120)]),
                           steps([60, 55, 50, 45], seconds: 60))),

        Workout(
            id: "end.pyramid30e", title: "30-minute Endurance Terraces",
            summary: "Twenty-two minutes without a break on aerobic terraces: 75, 85 and 95 % of your FTP, then back down the same steps.",
            goal: .endurance, difficulty: 4,
            segments: plan(steps([50, 55, 60, 65, 70]),
                           [steady(15, 100), steady(30, 55), steady(15, 100), steady(30, 55)],
                           [steady(360, 75), steady(240, 85), steady(120, 95), steady(240, 85), steady(360, 75)],
                           [steady(30, 55), steady(15, 100), steady(30, 55), steady(15, 100)],
                           [steady(150, 50)])),

        // MARK: Fat burning

        Workout(
            id: "fat.burning30", title: "30-minute Easy Surges",
            summary: "Five gradual surges from 75 to 95 % of your FTP, each after 2 minutes of easy riding.",
            goal: .fatBurning, difficulty: 3,
            segments: plan(
                steps([25, 30, 35, 40, 45, 50, 55, 60, 65, 70]),                       // 5:00 warm-up
                repeatBlock(5, plan([steady(120, 50)], steps([75, 80, 85, 90, 95]))),  // 5 × (2:00 recovery + 2:30 build)
                steps([65, 55, 45, 35, 35]))),                                         // 2:30 cool-down

        Workout(
            id: "fat.quick20", title: "20-minute Quick Burn",
            summary: "Short and steady: four moderate pushes with brief recoveries.",
            goal: .fatBurning, difficulty: 2,
            segments: ramp(240, from: 45, to: 65)
                + repeatBlock(4, [steady(120, 75), steady(60, 55)])
                + ramp(240, from: 55, to: 35)),

        Workout(
            id: "fat.hills30", title: "30-minute Rolling Hills",
            summary: "Three gentle climbs with easy descents in between.",
            goal: .fatBurning, difficulty: 2,
            segments: ramp(300, from: 45, to: 65)
                + repeatBlock(3, [steady(240, 70), steady(180, 58)])
                + ramp(240, from: 58, to: 38)),

        Workout(
            id: "fat.builder40", title: "40-minute Aerobic Builder",
            summary: "Three 10-minute blocks, each a little harder than the last.",
            goal: .fatBurning, difficulty: 3,
            segments: ramp(360, from: 45, to: 62)
                + [steady(600, 65), steady(600, 70), steady(600, 75)]
                + ramp(240, from: 60, to: 38)),

        // MARK: Endurance

        Workout(
            id: "end.sweetspot45", title: "45-minute Sweet Spot",
            summary: "Two long 12-minute efforts just below threshold.",
            goal: .threshold, difficulty: 4,
            segments: ramp(420, from: 45, to: 70)
                + repeatBlock(2, [steady(720, 88), steady(240, 55)])
                + ramp(360, from: 60, to: 35)),

        Workout(
            id: "end.long60", title: "60-minute Long Endurance",
            summary: "One hour of steady aerobic riding. Settle in and stay smooth.",
            goal: .endurance, difficulty: 3,
            segments: ramp(480, from: 45, to: 65)
                + [steady(2640, 68)]
                + ramp(480, from: 60, to: 35)),

        Workout(
            id: "end.pyramid30", title: "30-minute Pyramid",
            summary: "Climb the intensity in 4-minute steps, then come back down.",
            goal: .endurance, difficulty: 3,
            segments: ramp(360, from: 45, to: 65)
                + [steady(240, 70), steady(240, 80), steady(240, 90), steady(240, 80), steady(240, 70)]
                + ramp(240, from: 55, to: 35)),

        // MARK: Strength

        Workout(
            id: "str.hillrepeats30", title: "30-minute Hill Repeats",
            summary: "Four hard 3-minute climbs at a heavy resistance.",
            goal: .climbing, difficulty: 4,
            segments: ramp(360, from: 45, to: 70)
                + repeatBlock(4, [steady(180, 95), steady(120, 50)])
                + ramp(240, from: 55, to: 35)),

        Workout(
            id: "str.overunders25", title: "25-minute Over-Unders",
            summary: "Three rounds of 3 minutes steady, then a 1-minute surge above threshold.",
            goal: .threshold, difficulty: 4,
            segments: ramp(300, from: 45, to: 70)
                + repeatBlock(3, [steady(180, 90), steady(60, 110), steady(120, 55)])
                + ramp(120, from: 55, to: 40)),

        Workout(
            id: "str.power40", title: "40-minute Power Intervals",
            summary: "Six 1-minute power surges with long recoveries.",
            goal: .strength, difficulty: 5,
            segments: ramp(480, from: 45, to: 70)
                + repeatBlock(6, [steady(60, 130), steady(180, 50)])
                + ramp(480, from: 55, to: 35)),

        // MARK: More fat burning

        Workout(
            id: "fat.wake15", title: "15-minute Wake-Up",
            summary: "A short, easy start to the day: three light pushes, nothing hard.",
            goal: .recovery, difficulty: 1,
            segments: ramp(240, from: 45, to: 65)
                + repeatBlock(3, [steady(60, 72), steady(60, 55)])
                + ramp(300, from: 55, to: 35)),

        Workout(
            id: "fat.fartlek35", title: "35-minute Playful Pace",
            summary: "Six short surges at a brisk but comfortable effort, each followed by easy pedalling.",
            goal: .fatBurning, difficulty: 2,
            segments: ramp(300, from: 45, to: 65)
                + repeatBlock(6, [steady(90, 78), steady(150, 60)])
                + ramp(360, from: 55, to: 35)),

        Workout(
            id: "fat.base60", title: "60-minute Easy Base",
            summary: "An hour at an easy, steady pace to build your aerobic base and burn fat.",
            goal: .fatBurning, difficulty: 2,
            segments: ramp(480, from: 45, to: 62) + [steady(2640, 64)] + ramp(480, from: 58, to: 35)),

        // MARK: More endurance

        Workout(
            id: "end.threshold40", title: "40-minute Threshold",
            summary: "Two 10-minute efforts just under your FTP. Hard but controlled.",
            goal: .threshold, difficulty: 4,
            segments: ramp(480, from: 45, to: 75)
                + repeatBlock(2, [steady(600, 95), steady(240, 55)])
                + ramp(240, from: 55, to: 35)),

        Workout(
            id: "end.progressive50", title: "50-minute Progressive Tempo",
            summary: "Four 10-minute blocks, each 5 % harder than the one before.",
            goal: .endurance, difficulty: 4,
            segments: ramp(420, from: 45, to: 65)
                + [steady(600, 70), steady(600, 75), steady(600, 80), steady(600, 85)]
                + ramp(180, from: 60, to: 35)),

        Workout(
            id: "end.long90", title: "90-minute Endurance Ride",
            summary: "A long, even ride for time in the saddle. Fuel and drink along the way.",
            goal: .endurance, difficulty: 3,
            segments: ramp(600, from: 45, to: 65) + [steady(4200, 67)] + ramp(600, from: 60, to: 35)),

        // MARK: More strength

        Workout(
            id: "str.tabata25", title: "25-minute Tabata",
            summary: "Two sets of eight 20-second all-out efforts with 10 seconds of rest.",
            goal: .hiit, difficulty: 5,
            segments: ramp(480, from: 45, to: 70)
                + repeatBlock(8, [steady(20, 150), steady(10, 40)])
                + [steady(240, 50)]
                + repeatBlock(8, [steady(20, 150), steady(10, 40)])
                + ramp(300, from: 55, to: 35)),

        Workout(
            id: "str.microbursts35", title: "35-minute Microbursts",
            summary: "Two blocks of ten 30-second surges, each followed by 30 seconds of easy pedalling.",
            goal: .hiit, difficulty: 4,
            segments: ramp(360, from: 45, to: 70)
                + repeatBlock(10, [steady(30, 120), steady(30, 50)])
                + [steady(180, 50)]
                + repeatBlock(10, [steady(30, 120), steady(30, 50)])
                + ramp(360, from: 55, to: 35)),

        Workout(
            id: "str.ladder35", title: "35-minute Power Ladder",
            summary: "Efforts of 1, 2, 3, 2 and 1 minutes: climb up the ladder and back down.",
            goal: .strength, difficulty: 4,
            segments: ramp(600, from: 45, to: 70)
                + [steady(60, 115), steady(60, 50), steady(120, 110), steady(120, 50), steady(180, 105),
                   steady(180, 50), steady(120, 110), steady(120, 50), steady(60, 115), steady(60, 50)]
                + ramp(420, from: 55, to: 35)),

        // MARK: Third batch

        Workout(
            id: "fat.express10", title: "10-minute Express Ride",
            summary: "No time? Ten minutes to get the legs moving and the heart rate up a little.",
            goal: .recovery, difficulty: 1,
            segments: ramp(180, from: 45, to: 65) + [steady(300, 68)] + ramp(120, from: 60, to: 38)),

        Workout(
            id: "fat.cruise45", title: "45-minute Zone 2 Cruise",
            summary: "Steady, easy riding in the fat-burning zone. You should be able to hold a conversation.",
            goal: .fatBurning, difficulty: 2,
            segments: ramp(360, from: 45, to: 62) + [steady(2040, 65)] + ramp(300, from: 60, to: 38)),

        Workout(
            id: "fat.intervals30", title: "30-minute Fat Burn Intervals",
            summary: "Five gentle surges to keep the effort varied without ever going hard.",
            goal: .fatBurning, difficulty: 3,
            segments: ramp(240, from: 45, to: 65)
                + repeatBlock(5, [steady(150, 75), steady(90, 55)])
                + ramp(360, from: 55, to: 35)),

        Workout(
            id: "end.tempo20", title: "20-minute Tempo Sampler",
            summary: "Two 4-minute tempo efforts: a compact way to practise riding at a steady, firm pace.",
            goal: .endurance, difficulty: 3,
            segments: ramp(300, from: 45, to: 70)
                + repeatBlock(2, [steady(240, 85), steady(60, 55)])
                + ramp(300, from: 55, to: 35)),

        Workout(
            id: "end.surges45", title: "45-minute Steady and Surge",
            summary: "Five 6-minute steady blocks, each finished with a 1-minute lift.",
            goal: .endurance, difficulty: 3,
            segments: ramp(360, from: 45, to: 65)
                + repeatBlock(5, [steady(360, 72), steady(60, 90)])
                + ramp(240, from: 55, to: 35)),

        Workout(
            id: "end.sweetspot60", title: "60-minute Sweet Spot Long",
            summary: "Three 10-minute sweet-spot efforts. A big endurance session for a free evening.",
            goal: .threshold, difficulty: 4,
            segments: ramp(600, from: 45, to: 75)
                + repeatBlock(3, [steady(600, 90), steady(240, 55)])
                + ramp(480, from: 55, to: 35)),

        Workout(
            id: "str.sprints30", title: "30-minute Sprint Series",
            summary: "Eight 15-second all-out sprints, each followed by almost two minutes of easy pedalling.",
            goal: .hiit, difficulty: 4,
            segments: ramp(480, from: 45, to: 70)
                + repeatBlock(8, [steady(15, 160), steady(105, 45)])
                + ramp(360, from: 55, to: 35)),

        Workout(
            id: "str.overunders40", title: "40-minute Over-Unders",
            summary: "Three rounds of 5 minutes just under threshold, then 2 minutes just over it.",
            goal: .threshold, difficulty: 5,
            segments: ramp(480, from: 45, to: 75)
                + repeatBlock(3, [steady(300, 92), steady(120, 105), steady(120, 55)])
                + ramp(300, from: 55, to: 35)),

        Workout(
            id: "str.pyramid50", title: "50-minute Double Pyramid",
            summary: "Surges of 30, 60, 90 and 120 seconds, up and back down, ridden twice.",
            goal: .strength, difficulty: 5,
            segments: plan(ramp(540, from: 45, to: 70), pyramid, [steady(240, 50)], pyramid,
                           ramp(300, from: 55, to: 35))),

        // MARK: Fourth batch

        Workout(
            id: "fat.cadence20", title: "20-minute Gentle Cadence",
            summary: "Light, smooth pedalling to loosen the legs. Think of it as an active rest day.",
            goal: .recovery, difficulty: 1,
            segments: plan(ramp(300, from: 45, to: 60), [steady(600, 62)], ramp(300, from: 55, to: 35))),

        Workout(
            id: "fat.pyramid40", title: "40-minute Fat Burn Pyramid",
            summary: "Five 5-minute steps up and down between 65 and 75 % of your FTP.",
            goal: .fatBurning, difficulty: 3,
            segments: plan(ramp(480, from: 45, to: 62),
                           [steady(300, 65), steady(300, 70), steady(300, 75), steady(300, 70), steady(300, 65)],
                           ramp(420, from: 58, to: 35))),

        Workout(
            id: "end.rolling60", title: "60-minute Rolling Endurance",
            summary: "Six rounds of 5 minutes steady plus a 2-minute lift. Keeps a long ride interesting.",
            goal: .endurance, difficulty: 3,
            segments: plan(ramp(600, from: 45, to: 65),
                           repeatBlock(6, [steady(300, 66), steady(120, 74)]),
                           ramp(480, from: 58, to: 35))),

        Workout(
            id: "end.tempo40", title: "40-minute Tempo Builder",
            summary: "Three 7-minute tempo blocks at 82 % with 3 minutes of easy pedalling between them.",
            goal: .endurance, difficulty: 3,
            segments: plan(ramp(420, from: 45, to: 70),
                           repeatBlock(3, [steady(420, 82), steady(180, 55)]),
                           ramp(180, from: 55, to: 35))),

        Workout(
            id: "end.aerobic75", title: "75-minute Aerobic Long",
            summary: "Over an hour of steady aerobic work. Settle in, breathe easily, stay smooth.",
            goal: .endurance, difficulty: 3,
            segments: plan(ramp(600, from: 45, to: 65), [steady(3300, 68)], ramp(600, from: 60, to: 35))),

        Workout(
            id: "end.thresholdladder40", title: "40-minute Threshold Ladder",
            summary: "Efforts of 5, 4, 3 and 2 minutes at and just above your FTP, getting shorter and harder.",
            goal: .threshold, difficulty: 5,
            segments: plan(ramp(480, from: 45, to: 75),
                           [steady(300, 98), steady(180, 50), steady(240, 102), steady(180, 50),
                            steady(180, 106), steady(180, 50), steady(120, 110)],
                           ramp(540, from: 55, to: 35))),

        Workout(
            id: "str.vo2_35", title: "35-minute VO2 Intervals",
            summary: "Four 3-minute efforts at 110 % of your FTP with equal recoveries. Hard work.",
            goal: .hiit, difficulty: 5,
            segments: plan(ramp(540, from: 45, to: 75),
                           repeatBlock(4, [steady(180, 110), steady(180, 50)]),
                           ramp(120, from: 55, to: 35))),

        Workout(
            id: "str.hills45", title: "45-minute Climbing Series",
            summary: "Three long climbs at 92 %, then three short punchy ones at 120 %.",
            goal: .climbing, difficulty: 5,
            segments: plan(ramp(540, from: 45, to: 70),
                           repeatBlock(3, [steady(360, 92), steady(180, 55)]),
                           repeatBlock(3, [steady(60, 120), steady(60, 50)]),
                           ramp(180, from: 55, to: 35))),

        Workout(
            id: "str.sprintladder25", title: "25-minute Sprint Ladder",
            summary: "Sprints of 10, 20, 30, 20 and 10 seconds with two minutes of recovery after each.",
            goal: .hiit, difficulty: 4,
            segments: plan(ramp(540, from: 45, to: 70),
                           [steady(10, 160), steady(120, 45), steady(20, 155), steady(120, 45),
                            steady(30, 150), steady(120, 45), steady(20, 155), steady(120, 45),
                            steady(10, 160), steady(120, 45)],
                           ramp(270, from: 55, to: 35))),

        // MARK: Fifth batch: new categories

        Workout(
            id: "rec.flush20", title: "20-minute Recovery Flush",
            summary: "Very easy pedalling the day after a hard session. Keep the effort low and the legs loose.",
            goal: .recovery, difficulty: 1,
            segments: plan(ramp(240, from: 40, to: 55), [steady(720, 52)], ramp(240, from: 50, to: 35))),

        Workout(
            id: "rec.legs30", title: "30-minute Leg Refresh",
            summary: "Easy riding with a short, gentle lift every five minutes to keep the blood moving.",
            goal: .recovery, difficulty: 1,
            segments: plan(ramp(240, from: 40, to: 55),
                           repeatBlock(4, [steady(300, 54), steady(60, 60)]),
                           ramp(120, from: 55, to: 35))),

        Workout(
            id: "rec.active45", title: "45-minute Active Recovery",
            summary: "A long, very easy ride that helps recovery without adding fatigue.",
            goal: .recovery, difficulty: 1,
            segments: plan(ramp(420, from: 40, to: 55), [steady(1800, 55)], ramp(480, from: 50, to: 35))),

        Workout(
            id: "hiit.thirty20", title: "20-minute 30/30 Intervals",
            summary: "Ten rounds of 30 seconds hard and 30 seconds easy. Short, sharp and over quickly.",
            goal: .hiit, difficulty: 4,
            segments: plan(ramp(300, from: 45, to: 70),
                           repeatBlock(10, [steady(30, 130), steady(30, 45)]),
                           ramp(300, from: 55, to: 35))),

        Workout(
            id: "hiit.fortytwenty30", title: "30-minute 40/20 Intervals",
            summary: "Two sets of eight rounds: 40 seconds hard, 20 seconds easy, with a 3-minute break between sets.",
            goal: .hiit, difficulty: 5,
            segments: plan(ramp(420, from: 45, to: 70),
                           repeatBlock(8, [steady(40, 125), steady(20, 45)]),
                           [steady(180, 50)],
                           repeatBlock(8, [steady(40, 125), steady(20, 45)]),
                           ramp(240, from: 55, to: 35))),

        Workout(
            id: "clm.longclimb35", title: "35-minute Long Climb",
            summary: "One 20-minute climb that gets steadily steeper, from 75 to 95 % of your FTP.",
            goal: .climbing, difficulty: 4,
            segments: plan(ramp(480, from: 45, to: 70), ramp(1200, from: 75, to: 95), ramp(420, from: 55, to: 35))),

        Workout(
            id: "clm.rollers40", title: "40-minute Rolling Climbs",
            summary: "Five 4-minute climbs at 88 % with 2-minute descents. Stay seated and keep it smooth.",
            goal: .climbing, difficulty: 4,
            segments: plan(ramp(480, from: 45, to: 70),
                           repeatBlock(5, [steady(240, 88), steady(120, 58)]),
                           ramp(120, from: 55, to: 35))),

        Workout(
            id: "clm.seated30", title: "30-minute Seated Climbs",
            summary: "Four 3.5-minute seated climbs. Heavy resistance, low cadence, upright and steady.",
            goal: .climbing, difficulty: 3,
            segments: plan(ramp(420, from: 45, to: 70),
                           repeatBlock(4, [steady(210, 88, cadence: 60), steady(90, 55)]),
                           ramp(180, from: 55, to: 35))),

        Workout(
            id: "clm.summit50", title: "50-minute Summit Finish",
            summary: "A 30-minute progressive climb from 65 to 98 % of your FTP, then a long cool-down.",
            goal: .climbing, difficulty: 5,
            segments: plan(ramp(600, from: 45, to: 70), ramp(1800, from: 65, to: 98), ramp(600, from: 60, to: 35))),

        Workout(
            id: "thr.twentyx2", title: "60-minute Two by Twenty",
            summary: "The classic threshold session: two 20-minute efforts at 92 % of your FTP.",
            goal: .threshold, difficulty: 5,
            segments: plan(ramp(600, from: 45, to: 75),
                           [steady(1200, 92), steady(240, 50), steady(1200, 92)],
                           ramp(360, from: 55, to: 35))),

        Workout(
            id: "cad.spinups30", title: "30-minute Fast Feet",
            summary: "Six 1-minute cadence efforts: pedal as fast and as smoothly as you can, without bouncing.",
            goal: .cadence, difficulty: 2,
            segments: plan(ramp(300, from: 45, to: 65),
                           repeatBlock(6, [steady(60, 62, cadence: 105), steady(150, 55)]),
                           ramp(240, from: 55, to: 35))),

        Workout(
            id: "cad.pyramid25", title: "25-minute Cadence Pyramid",
            summary: "Fast-pedalling efforts of 1, 1.5 and 2 minutes, up and down. Keep your upper body still.",
            goal: .cadence, difficulty: 2,
            segments: plan(ramp(360, from: 45, to: 65),
                           [steady(60, 65, cadence: 100), steady(60, 55), steady(90, 68, cadence: 100), steady(90, 55), steady(120, 70, cadence: 100),
                            steady(120, 55), steady(90, 68, cadence: 100), steady(90, 55), steady(60, 65, cadence: 100), steady(60, 55)],
                           ramp(300, from: 55, to: 35))),

        Workout(
            id: "cad.smooth45", title: "45-minute Smooth Pedalling",
            summary: "Three 8-minute blocks at a steady pace. Focus on a round, even pedal stroke.",
            goal: .cadence, difficulty: 3,
            segments: plan(ramp(420, from: 45, to: 65),
                           repeatBlock(3, [steady(480, 64, cadence: 90), steady(120, 55)]),
                           ramp(480, from: 55, to: 35))),

        Workout(
            id: "str.torque40", title: "40-minute Big Gear Torque",
            summary: "Five 4-minute efforts at 85 % with the heaviest resistance you can turn slowly and smoothly.",
            goal: .strength, difficulty: 4,
            segments: plan(ramp(480, from: 45, to: 70),
                           repeatBlock(5, [steady(240, 85, cadence: 55), steady(120, 50)]),
                           ramp(120, from: 55, to: 35))),

        Workout(
            id: "str.mixed30", title: "30-minute Mixed Strength",
            summary: "Three rounds of a long, a medium and a short effort, each harder than the last.",
            goal: .strength, difficulty: 4,
            segments: plan(ramp(360, from: 45, to: 70),
                           repeatBlock(3, [steady(90, 100), steady(90, 50), steady(60, 115), steady(60, 50),
                                           steady(30, 130), steady(90, 50)]),
                           ramp(180, from: 55, to: 35))),

        // MARK: Newer additions (generic structures: ramps, long intervals, race simulation, terrain)

        Workout(
            id: "str.ramp30", title: "30-minute Ramp Up",
            summary: "Twenty minutes of steadily rising effort, one small step every minute, from easy to above threshold. Stop when you must: every minute counts.",
            goal: .strength, difficulty: 4,
            segments: plan(ramp(300, from: 45, to: 60),
                           ramp(1200, from: 60, to: 115, stepSeconds: 60),
                           ramp(300, from: 55, to: 35))),

        Workout(
            id: "hiit.fiveby5", title: "60-minute 5x5 VO2 Max",
            summary: "The classic: five 5-minute efforts just above threshold, each followed by 4 minutes of easy pedalling.",
            goal: .hiit, difficulty: 5,
            segments: plan(ramp(480, from: 45, to: 75),
                           repeatBlock(5, [steady(300, 108), steady(240, 50)]),
                           ramp(420, from: 55, to: 35))),

        Workout(
            id: "hiit.crit35", title: "35-minute Criterium Simulation",
            summary: "Race-style: four laps of a steady push, a sharp attack and a short recovery, then a long final sprint.",
            goal: .hiit, difficulty: 4,
            segments: plan(ramp(420, from: 45, to: 75),
                           repeatBlock(4, [steady(240, 85), steady(20, 130), steady(100, 70)]),
                           [steady(60, 120)],
                           ramp(180, from: 55, to: 35))),

        Workout(
            id: "clm.stage50", title: "50-minute Stage Race Day",
            summary: "Rolling terrain, a long climb that gets steeper, a short descent and a hard finish.",
            goal: .climbing, difficulty: 4,
            segments: plan(ramp(300, from: 45, to: 65),
                           repeatBlock(3, [steady(180, 70), steady(120, 85), steady(180, 65)]),
                           ramp(600, from: 80, to: 95, stepSeconds: 60),
                           [steady(180, 50), steady(240, 100)],
                           ramp(240, from: 55, to: 35))),

        Workout(
            id: "thr.threex10", title: "50-minute 3x10 Threshold",
            summary: "Three 10-minute efforts just below threshold power with 4 minutes of easy pedalling between them.",
            goal: .threshold, difficulty: 4,
            segments: plan(ramp(480, from: 45, to: 80),
                           repeatBlock(3, [steady(600, 98), steady(240, 50)]))),

        Workout(
            id: "hiit.openers25", title: "25-minute Openers",
            summary: "A short, sharp session for the day before a race or hard ride: a few surges to wake the legs up without tiring them.",
            goal: .hiit, difficulty: 3,
            segments: plan(ramp(420, from: 45, to: 65),
                           repeatBlock(3, [steady(30, 125), steady(150, 55)]),
                           [steady(240, 75)],
                           repeatBlock(2, [steady(20, 140), steady(100, 55)]),
                           ramp(60, from: 55, to: 40))),

        Workout(
            id: "clm.pass60", title: "60-minute Mountain Pass",
            summary: "A long climb in six steps, a short break, a second climb and a final push over the top.",
            goal: .climbing, difficulty: 5,
            segments: plan(ramp(600, from: 45, to: 70),
                           [steady(300, 82), steady(240, 90), steady(300, 85), steady(240, 95), steady(300, 88), steady(240, 100)],
                           [steady(240, 50)],
                           [steady(300, 90), steady(180, 100), steady(60, 120)],
                           ramp(600, from: 55, to: 35))),

        Workout(
            id: "cad.ladder35", title: "35-minute Cadence Ladder",
            summary: "Two climbs up a ladder of 80, 90, 100 and 110 rpm at the same easy effort. Stay smooth at every rung.",
            goal: .cadence, difficulty: 3,
            segments: plan(ramp(420, from: 45, to: 65),
                           repeatBlock(2, [steady(120, 62, cadence: 80), steady(120, 62, cadence: 90),
                                           steady(120, 62, cadence: 100), steady(120, 62, cadence: 110), steady(120, 50)]),
                           ramp(480, from: 55, to: 35))),

        Workout(
            id: "end.tempofinish40", title: "40-minute Endurance with Tempo Finish",
            summary: "Twenty minutes of easy endurance, then ten minutes at tempo to practise pushing on when tired.",
            goal: .endurance, difficulty: 3,
            segments: plan(ramp(420, from: 45, to: 65),
                           [steady(1200, 66), steady(600, 82)],
                           ramp(180, from: 60, to: 35))),

        Workout(
            id: "end.twobyten30", title: "30-minute 2x10 Tempo",
            summary: "Two 10-minute tempo blocks with a 2-minute break: a compact session for a busy day.",
            goal: .endurance, difficulty: 3,
            segments: plan(ramp(360, from: 45, to: 70),
                           repeatBlock(2, [steady(600, 82), steady(120, 55)])))
    ]

    /// 30/60/90/120/90/60/30-second surges, each followed by an equal-length recovery (16 minutes).
    private static let pyramid: [Segment] = [30, 60, 90, 120, 90, 60, 30].flatMap { (seconds: TimeInterval) in
        [steady(seconds, seconds <= 30 ? 120 : seconds <= 60 ? 115 : seconds <= 90 ? 110 : 105), steady(seconds, 50)]
    }

    /// One open-ended free segment (60 min cap): manual resistance, no targets.
    public static let freeRide = Workout(
        id: "free", title: "60-minute Free Ride", summary: "Ride at your own pace and set the resistance yourself.",
        goal: .endurance, difficulty: 1,
        segments: [Segment(duration: 3600, startIntensity: 60, mode: .free)])

    public static func workouts(for goal: WorkoutGoal) -> [Workout] {
        all.filter { $0.goal == goal }
    }
}
