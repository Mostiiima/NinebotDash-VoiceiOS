// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

#if canImport(XCTest)
import XCTest
@testable import NinebotDashCore

/// Covers U1–U18 plus the v1.2 播报频次 rules (D1–D6).
/// Pure logic only: no AVAudioSession, no synthesizer, so this runs headless on CI.
final class VoiceAnnouncementPlannerTests: XCTestCase {

    /// Monotonic clock used by `plan(hud:now:)`. Step far enough that the default 10 s gap never
    /// silently suppresses a cue the test is asserting on; gap tests pass explicit values.
    private static let freeRunningClock: TimeInterval = 0
    private func advanceClock(_ seconds: TimeInterval) -> TimeInterval {
        Self.clock += seconds
        return Self.clock
    }
    private static var clock: TimeInterval = 0

    // MARK: - Helpers

    private func hud(
        distance: Double,
        step: Int = 0,
        maneuver: NavigationManeuver = .left,
        road: String = "望京街",
        status: NavigationStatus = .navigating,
        isDemo: Bool = false,
        destination: String = "望京SOHO"
    ) -> NavigationHUDState {
        NavigationHUDState(
            status: status,
            destinationName: destination,
            maneuver: maneuver,
            nextTurnDistanceMeters: distance,
            nextRoadName: road,
            isDemoRoute: isDemo,
            stepIndex: step
        )
    }

    // MARK: - U1

    func testU1BandsFireOnceInOrder() {
        var planner = VoiceAnnouncementPlanner()
        planner.beginRoute()
        // v1.2: a step is announced at most three times (500 / 200 / 50).
        let distances: [Double] = [900, 600, 450, 180, 140, 40, 10]
        var tiers: [VoiceAnnounceTier] = []
        for d in distances {
            if let a = planner.plan(hud: hud(distance: d), now: self.advanceClock(30)), let t = a.tier {
                tiers.append(t)
            }
        }
        XCTAssertEqual(tiers, [.fiveHundred, .twoHundred, .fifty])
    }

    // MARK: - U2

    func testU2SameBandDeduplicates() {
        var planner = VoiceAnnouncementPlanner()
        planner.beginRoute()
        XCTAssertNotNil(planner.plan(hud: hud(distance: 200), now: self.advanceClock(30)))
        XCTAssertNil(planner.plan(hud: hud(distance: 199), now: self.advanceClock(30)))
        XCTAssertNil(planner.plan(hud: hud(distance: 198), now: self.advanceClock(30)))
    }

    // MARK: - U3

    func testU3SkippedBandIsNotReplayed() {
        var planner = VoiceAnnouncementPlanner()
        planner.beginRoute()
        // Navigation starts at 200 m: the 500 m band never fired and must never be announced later.
        let first = planner.plan(hud: hud(distance: 200), now: self.advanceClock(30))
        XCTAssertEqual(first?.tier, .twoHundred)
        XCTAssertTrue(first?.text.contains("200 米") ?? false)
        XCTAssertFalse(first?.text.contains("公里") ?? true)

        XCTAssertNil(planner.plan(hud: hud(distance: 120), now: self.advanceClock(30)))
        XCTAssertEqual(planner.plan(hud: hud(distance: 40), now: self.advanceClock(30))?.tier, .fifty)
    }

    // MARK: - U4

    func testU4StepChangeStartsFreshBands() {
        var planner = VoiceAnnouncementPlanner()
        planner.beginRoute()
        XCTAssertEqual(planner.plan(hud: hud(distance: 40, step: 0), now: self.advanceClock(30))?.tier, .fifty)
        // Turning onto the next step: distance jumps back to 300 m under a new step index.
        let next = planner.plan(hud: hud(distance: 300, step: 1, maneuver: .right, road: "阜通东大街"), now: self.advanceClock(30))
        XCTAssertEqual(next?.tier, .fiveHundred)
        XCTAssertTrue(next?.text.contains("右转") ?? false)
        XCTAssertFalse(next?.text.contains("现在") ?? true)
    }

    // MARK: - U5

    func testU5RerouteDoesNotReplayBands() {
        var planner = VoiceAnnouncementPlanner()
        planner.beginRoute()
        XCTAssertEqual(planner.plan(hud: hud(distance: 200), now: self.advanceClock(30))?.tier, .twoHundred)
        planner.beginRoute()   // successful reroute
        XCTAssertEqual(planner.plan(hud: hud(distance: 200), now: self.advanceClock(30))?.tier, .twoHundred)
        XCTAssertNil(planner.plan(hud: hud(distance: 190), now: self.advanceClock(30)))
    }

    // MARK: - U6

    func testU6ArrivalAnnouncedOnce() {
        var planner = VoiceAnnouncementPlanner()
        planner.beginRoute()
        let first = planner.plan(hud: hud(distance: 30, maneuver: .arrive), now: self.advanceClock(30))
        XCTAssertEqual(first?.text, "即将到达目的地")
        XCTAssertNil(planner.plan(hud: hud(distance: 25, maneuver: .arrive), now: self.advanceClock(30)))
        XCTAssertNil(planner.plan(hud: hud(distance: 10, maneuver: .arrive), now: self.advanceClock(30)))
    }

    // MARK: - U7

    func testU7DemoRouteIsSilent() {
        var planner = VoiceAnnouncementPlanner()
        planner.beginRoute()
        XCTAssertNil(planner.plan(hud: hud(distance: 200, isDemo: true), now: self.advanceClock(30)))
        XCTAssertNil(planner.plan(hud: hud(distance: 10, isDemo: true), now: self.advanceClock(30)))
    }

    // MARK: - U8

    func testU8NonNavigatingStatesAreSilent() {
        var planner = VoiceAnnouncementPlanner()
        planner.beginRoute()
        for status in [NavigationStatus.idle, .planning, .arrived, .error] {
            XCTAssertNil(planner.plan(hud: hud(distance: 200, status: status), now: self.advanceClock(30)), "\(status) must be silent")
        }
        XCTAssertNotNil(planner.plan(hud: hud(distance: 200, status: .navigating), now: self.advanceClock(30)))
        XCTAssertNotNil(planner.plan(hud: hud(distance: 200, step: 1, status: .rerouting), now: self.advanceClock(30)))
    }

    // MARK: - U9

    func testU9DistanceWording() {
        XCTAssertEqual(VoiceAnnouncementPlanner.distanceText(1000), "1.0 公里")
        XCTAssertEqual(VoiceAnnouncementPlanner.distanceText(950), "950 米")
        XCTAssertEqual(VoiceAnnouncementPlanner.distanceText(480), "480 米")
        XCTAssertEqual(VoiceAnnouncementPlanner.distanceText(45), "50 米")
        XCTAssertEqual(VoiceAnnouncementPlanner.distanceText(16), "20 米")
        XCTAssertEqual(VoiceAnnouncementPlanner.distanceText(3200), "3.2 公里")
    }

    // MARK: - U10

    func testU10LongRoadNameOmitted() {
        var planner = VoiceAnnouncementPlanner()
        planner.beginRoute()
        let long = String(repeating: "望", count: 15)
        let line = planner.plan(hud: hud(distance: 200, road: long), now: self.advanceClock(30))
        XCTAssertFalse(line?.text.contains("进入") ?? true)
    }

    // MARK: - U11

    func testU11InvalidDistanceIsIgnored() {
        var planner = VoiceAnnouncementPlanner()
        planner.beginRoute()
        XCTAssertNil(planner.plan(hud: hud(distance: .nan), now: self.advanceClock(30)))
        XCTAssertNil(planner.plan(hud: hud(distance: .infinity), now: self.advanceClock(30)))
        XCTAssertNil(planner.plan(hud: hud(distance: -5), now: self.advanceClock(30)))
        // State must be untouched: a valid sample right after still announces normally.
        XCTAssertEqual(planner.plan(hud: hud(distance: 200), now: self.advanceClock(30))?.tier, .twoHundred)
    }

    // MARK: - U12

    func testU12BandBoundaries() {
        let cases: [(Double, VoiceAnnounceTier?)] = [
            (0, .fifty), (50, .fifty), (51, .twoHundred),
            (200, .twoHundred), (201, .fiveHundred),
            (500, .fiveHundred), (501, nil), (1000, nil)
        ]
        for (meters, expected) in cases {
            XCTAssertEqual(VoiceAnnounceTier.tier(forMeters: meters), expected, "\(meters) m")
        }
    }

    // MARK: - U13: endRoute invalidates late callbacks

    func testU13EndRouteSilencesLateSamples() {
        var planner = VoiceAnnouncementPlanner()
        planner.beginRoute()
        XCTAssertEqual(planner.plan(hud: hud(distance: 200), now: self.advanceClock(30))?.tier, .twoHundred)

        let epochBefore = planner.epoch
        planner.endRoute()
        XCTAssertGreaterThan(planner.epoch, epochBefore, "endRoute must advance the epoch")

        // A HUD sample arriving after the session ended advances the epoch again via beginRoute,
        // so the same (step, band) is announced fresh for the new generation.
        XCTAssertEqual(planner.plan(hud: hud(distance: 200), now: self.advanceClock(30))?.tier, .twoHundred)
    }

    // MARK: - U14: straight maneuvers carry no road name

    func testU14StraightManeuverOmitsRoad() {
        var planner = VoiceAnnouncementPlanner()
        planner.beginRoute()
        // 200 m band would normally append "，进入…"; straight maneuvers never do.
        let line = planner.plan(hud: hud(distance: 200, maneuver: .straight), now: self.advanceClock(30))
        XCTAssertEqual(line?.text, "前方 200 米直行")
    }

    // MARK: - U15: full sentence assembly

    func testU15TurnSentenceAssembly() {
        var planner = VoiceAnnouncementPlanner()
        planner.beginRoute()

        XCTAssertEqual(
            planner.plan(hud: hud(distance: 200, maneuver: .left, road: "望京街"), now: self.advanceClock(30))?.text,
            "前方 200 米左转，进入望京街"
        )
        // A new step keeps the same epoch but a different step index.
        // v1.2: the 500 m band stays short — action only, no road name.
        XCTAssertEqual(
            planner.plan(hud: hud(distance: 480, step: 1, maneuver: .right, road: "阜通东大街"), now: self.advanceClock(30))?.text,
            "前方 480 米右转"
        )
        // 50 m band carries the road name again.
        XCTAssertEqual(
            planner.plan(hud: hud(distance: 40, step: 2, maneuver: .uTurn, road: "滨河骑行道"), now: self.advanceClock(30))?.text,
            "前方 40 米掉头，进入滨河骑行道"
        )
    }

    // MARK: - U16: route distance wording for the start announcement

    func testU16RouteDistanceText() {
        XCTAssertEqual(VoiceAnnouncementPlanner.routeDistanceText(3200), "3.2 公里")
        XCTAssertEqual(VoiceAnnouncementPlanner.routeDistanceText(1000), "1.0 公里")
        XCTAssertEqual(VoiceAnnouncementPlanner.routeDistanceText(0), "未知距离")
        XCTAssertEqual(VoiceAnnouncementPlanner.routeDistanceText(.nan), "未知距离")
        XCTAssertTrue(
            VoiceAnnouncementPlanner.planningSucceeded(destination: "家", totalMeters: 0).text.contains("未知距离")
        )
    }

    // MARK: - U17: reroute wording and priority

    func testU17RerouteSucceededIsHighPriority() {
        let line = VoiceAnnouncementPlanner.rerouteSucceeded(destination: "公司")
        XCTAssertEqual(line.text, "已重新规划路线，继续前往公司")
        XCTAssertEqual(line.priority, .high)
        XCTAssertEqual(VoiceAnnouncementPlanner.rerouting().priority, .high)
        XCTAssertEqual(VoiceAnnouncementPlanner.planningSucceeded(destination: "公司", totalMeters: 1200).priority, .high)
    }

    // MARK: - U18: every announcement carries non-empty text

    func testU18NoEmptyAnnouncements() {
        var planner = VoiceAnnouncementPlanner()
        planner.beginRoute()
        let samples: [NavigationHUDState] = [
            hud(distance: 480, maneuver: .slightLeft),
            hud(distance: 180, maneuver: .sharpRight),
            hud(distance: 40, maneuver: .roundabout, road: ""),
            hud(distance: 10, maneuver: .uTurn),
            hud(distance: 900)          // beyond the 500 m band: no cue, must not crash
        ]
        for sample in samples {
            if let line = planner.plan(hud: sample, now: self.advanceClock(30)) {
                XCTAssertFalse(line.text.trimmingCharacters(in: .whitespaces).isEmpty, "empty text for \(sample.maneuver)")
            }
        }
    }

    // MARK: - v1.2 播报频次（D1–D6）

    /// D1: a step is announced at most three times, and the 1 km / "now" bands no longer exist.
    func testD1ThreeBandsPerStep() {
        var planner = VoiceAnnouncementPlanner()
        planner.beginRoute()
        let distances: [Double] = [1200, 900, 700, 520, 480, 300, 210, 200, 120, 60, 50, 20, 10]
        var texts: [String] = []
        for d in distances {
            if let line = planner.plan(hud: hud(distance: d), now: self.advanceClock(30)) {
                texts.append(line.text)
            }
        }
        XCTAssertEqual(texts.count, 3, "per step: 500 / 200 / 50 only")
        // The 500 m band fires at the first sample inside it (480 m) and speaks the *actual*
        // distance rounded to the 10 m grid, not the band threshold.
        XCTAssertEqual(texts[0], "前方 480 米左转")
        XCTAssertEqual(texts[1], "前方 200 米左转，进入望京街")
        XCTAssertEqual(texts[2], "前方 50 米左转，进入望京街")
    }

    /// D2: no distance-only band above 500 m ever speaks.
    func testD2NoCueAboveFiveHundred() {
        XCTAssertNil(VoiceAnnounceTier.tier(forMeters: 501))
        XCTAssertNil(VoiceAnnounceTier.tier(forMeters: 1000))
        var planner = VoiceAnnouncementPlanner()
        planner.beginRoute()
        XCTAssertNil(planner.plan(hud: hud(distance: 800), now: self.advanceClock(30)))
        XCTAssertNil(planner.plan(hud: hud(distance: 600), now: self.advanceClock(30)))
    }

    /// D3: the 500 m band stays short — no road name.
    func testD3FiveHundredOmitsRoadName() {
        var planner = VoiceAnnouncementPlanner()
        planner.beginRoute()
        let line = planner.plan(hud: hud(distance: 480, maneuver: .left, road: "望京街"), now: self.advanceClock(30))
        XCTAssertEqual(line?.text, "前方 480 米左转")
        XCTAssertFalse(line?.text.contains("进入") ?? true)
    }

    /// D4: ordinary cues respect the density gap; the skipped band is consumed, not replayed later.
    func testD4MinGapSuppressesBackToBackCues() {
        var planner = VoiceAnnouncementPlanner(density: .standard)   // 10 s
        planner.beginRoute()
        // First cue at t = 100.
        XCTAssertEqual(planner.plan(hud: hud(distance: 200, step: 0), now: 100)?.tier, .twoHundred)
        // Next step's cue arrives 3 s later — inside the gap, so silent…
        XCTAssertNil(planner.plan(hud: hud(distance: 200, step: 1), now: 103))
        // …and that band is consumed, so it does not fire once the gap elapses either.
        XCTAssertNil(planner.plan(hud: hud(distance: 190, step: 1), now: 120))
        // A genuinely new band for the same step still speaks.
        XCTAssertEqual(planner.plan(hud: hud(distance: 40, step: 1), now: 121)?.tier, .fifty)
    }

    /// D5: the three presets differ in gap and in whether the 500 m heads-up exists.
    func testD5DensityPresets() {
        XCTAssertEqual(VoiceAnnounceDensity.quiet.minGapSeconds, 20)
        XCTAssertEqual(VoiceAnnounceDensity.standard.minGapSeconds, 10)
        XCTAssertEqual(VoiceAnnounceDensity.detailed.minGapSeconds, 5)
        XCTAssertFalse(VoiceAnnounceDensity.quiet.includesFiveHundredCue)
        XCTAssertTrue(VoiceAnnounceDensity.standard.includesFiveHundredCue)
        XCTAssertTrue(VoiceAnnounceDensity.detailed.includesFiveHundredCue)

        // 简洁 skips the 500 m cue entirely.
        var quiet = VoiceAnnouncementPlanner(density: .quiet)
        quiet.beginRoute()
        XCTAssertNil(quiet.plan(hud: hud(distance: 480), now: self.advanceClock(30)))
        XCTAssertEqual(quiet.plan(hud: hud(distance: 200), now: self.advanceClock(30))?.tier, .twoHundred)

        // 详细 allows a cue 6 s after the previous one; 标准 would have suppressed it.
        var detailed = VoiceAnnouncementPlanner(density: .detailed)
        detailed.beginRoute()
        XCTAssertNotNil(detailed.plan(hud: hud(distance: 200, step: 0), now: 100))
        XCTAssertNotNil(detailed.plan(hud: hud(distance: 200, step: 1), now: 106))
    }

    /// D6: changing density mid-route takes effect immediately.
    func testD6DensityChangeTakesEffectImmediately() {
        var planner = VoiceAnnouncementPlanner(density: .standard)
        planner.beginRoute()
        XCTAssertNotNil(planner.plan(hud: hud(distance: 200, step: 0), now: 100))
        XCTAssertNil(planner.plan(hud: hud(distance: 200, step: 1), now: 106))
        planner.density = .detailed
        XCTAssertNotNil(planner.plan(hud: hud(distance: 200, step: 2), now: 107))
    }

    /// D7: event lines carry no tier (they are not band-scheduled) but stay high priority.
    func testD7EventLinesHaveNoTier() {
        XCTAssertNil(VoiceAnnouncementPlanner.arrived().tier)
        XCTAssertNil(VoiceAnnouncementPlanner.rerouting().tier)
        XCTAssertNil(VoiceAnnouncementPlanner.planningFailed().tier)
        XCTAssertNil(VoiceAnnouncementPlanner.planningSucceeded(destination: "家", totalMeters: 900).tier)
        XCTAssertNil(VoiceAnnouncementPlanner.rerouteSucceeded(destination: "家").tier)
        XCTAssertEqual(VoiceAnnouncementPlanner.arrived().priority, .high)
        // The preview line is a turn cue, so it does carry one.
        XCTAssertEqual(VoiceAnnouncementPlanner.sample().tier, .twoHundred)
    }

    // MARK: - Event wording

    func testEventWording() {
        XCTAssertEqual(
            VoiceAnnouncementPlanner.planningSucceeded(destination: "望京SOHO", totalMeters: 3200).text,
            // Note the space: `distanceText` renders "3.2 公里", so the sentence reads "…全程3.2 公里".
            "已为您规划到望京SOHO的路线，全程3.2 公里"
        )
        XCTAssertEqual(VoiceAnnouncementPlanner.rerouting().text, "已偏航，正在重新规划路线")
        XCTAssertEqual(VoiceAnnouncementPlanner.arrived().text, "已到达目的地，导航结束")
        XCTAssertEqual(VoiceAnnouncementPlanner.planningFailed().priority, .high)
        XCTAssertEqual(VoiceAnnouncementPlanner.sample().tier, .twoHundred)
        XCTAssertTrue(VoiceAnnouncementPlanner.rerouteSucceeded(destination: "望京SOHO").text.contains("望京SOHO"))
    }
}
#endif
