// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

import Foundation

/// Delivery urgency for a single announcement.
public enum VoiceAnnouncePriority: Int, Sendable, Comparable {
    case normal = 1
    case high = 2

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Distance bands at which a turn is announced.
///
/// Since v1.2 (播报频次优化) a step is announced at most **three** times: 500 m, 200 m and 50 m.
/// Bands are **mutually exclusive ranges**, not independent thresholds.
///
/// | band | range (m) |
/// | :--- | :--- |
/// | `fiveHundred` | (200, 500] |
/// | `twoHundred` | (50, 200] |
/// | `fifty` | [0, 50] |
public enum VoiceAnnounceTier: Int, CaseIterable, Sendable, Comparable {
    case fiveHundred = 0
    case twoHundred = 1
    case fifty = 2

    /// Inclusive upper bound of the band, in meters.
    public var thresholdMeters: Double {
        switch self {
        case .fiveHundred: return 500
        case .twoHundred: return 200
        case .fifty: return 50
        }
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// The single band covering `meters`, or `nil` when the turn is still farther than 500 m
    /// (or the value is not usable at all).
    ///
    /// The search runs from the narrowest band upwards. Searching in declaration order instead
    /// would make `.fiveHundred` match everything at or below 500 m and leave the closer bands
    /// unreachable.
    public static func tier(forMeters meters: Double) -> VoiceAnnounceTier? {
        guard meters.isFinite, meters >= 0, meters <= 500 else { return nil }
        return allCases.reversed().first { meters <= $0.thresholdMeters }
    }
}

/// How chatty guidance should be. Mirrors the Android `Density` presets so both platforms
/// behave identically for the same rider preference.
public enum VoiceAnnounceDensity: String, CaseIterable, Hashable, Sendable, Identifiable {
    /// Dense junctions / riders who dislike chatter: long gap, no early 500 m cue.
    case quiet
    /// Daily riding.
    case standard
    /// Unfamiliar roads where a longer heads-up is wanted.
    case detailed

    public var id: String { rawValue }

    /// Minimum gap between two ordinary turn cues.
    public var minGapSeconds: TimeInterval {
        switch self {
        case .quiet: return 20
        case .standard: return 10
        case .detailed: return 5
        }
    }

    /// Whether the early 500 m heads-up is spoken at all.
    public var includesFiveHundredCue: Bool {
        self != .quiet
    }

    /// Chinese label for the settings row.
    public var displayName: String {
        switch self {
        case .quiet: return "简洁"
        case .standard: return "标准"
        case .detailed: return "详细"
        }
    }

    public var summary: String {
        switch self {
        case .quiet: return "间隔 20 秒，不播 500 米提前提示"
        case .standard: return "间隔 10 秒，三个档位齐全"
        case .detailed: return "间隔 5 秒，陌生路段提前准备"
        }
    }
}

/// De-duplication key: one announcement per (route generation, step, band).
public struct VoiceAnnounceKey: Hashable, Sendable {
    public let epoch: UInt64
    public let step: Int
    public let tier: Int

    public init(epoch: UInt64, step: Int, tier: Int) {
        self.epoch = epoch
        self.step = step
        self.tier = tier
    }
}

/// One ready-to-speak line.
///
/// `tier` is `nil` for event lines (route ready / reroute / arrival / failure) because those are
/// not band-scheduled turn cues.
public struct VoiceAnnouncement: Equatable, Sendable {
    public let text: String
    public let tier: VoiceAnnounceTier?
    public let priority: VoiceAnnouncePriority

    public init(text: String, tier: VoiceAnnounceTier?, priority: VoiceAnnouncePriority) {
        self.text = text
        self.tier = tier
        self.priority = priority
    }
}

/// Pure decision layer for iOS voice guidance: decides *what* to announce and *when*, never how to
/// speak it. Deliberately free of every audio/UI framework import so it stays fully unit-testable.
///
/// Invariants:
/// - one announcement per (epoch, step, band);
/// - bands are consumed from far to near, never replayed out of order;
/// - every (re)plan starts a new epoch, so a reroute cannot collide with already-spoken keys;
/// - ordinary turn cues respect `density.minGapSeconds`;
/// - demo routes and non-navigating states produce nothing.
public struct VoiceAnnouncementPlanner: Sendable {
    /// Monotonic route generation. Bumped by `beginRoute()`/`endRoute()`.
    public private(set) var epoch: UInt64 = 0
    /// Step currently being announced, taken from `NavigationHUDState.stepIndex`.
    public private(set) var step: Int = 0
    /// User preference; drives both the gap and whether the 500 m cue exists.
    public var density: VoiceAnnounceDensity

    private var spoken: Set<VoiceAnnounceKey> = []
    private var arrivalAnnounced = false
    /// Timestamp of the last *normal* (turn) cue, used to enforce `density.minGapSeconds`.
    private var lastNormalCueAt: TimeInterval = -.infinity

    public init(density: VoiceAnnounceDensity = .standard) {
        self.density = density
    }

    /// Starts a new route generation (first plan or a successful reroute). Old keys stop matching
    /// because the epoch changed, which is what prevents a reroute from replaying every band.
    public mutating func beginRoute() {
        epoch &+= 1
        spoken.removeAll(keepingCapacity: true)
        step = 0
        arrivalAnnounced = false
        lastNormalCueAt = -.infinity
    }

    /// Ends the session. Advancing the epoch also makes any late HUD callback a no-op.
    public mutating func endRoute() {
        beginRoute()
    }

    /// Feeds one HUD sample; returns the line to speak, or `nil` when nothing is due.
    ///
    /// - Parameter now: monotonic seconds (e.g. `ProcessInfo.processInfo.systemUptime`). Injected
    ///   rather than read from the clock so the gap rule is deterministic under test.
    public mutating func plan(hud: NavigationHUDState, now: TimeInterval) -> VoiceAnnouncement? {
        guard hud.status == .navigating || hud.status == .rerouting else { return nil }
        guard !hud.isDemoRoute else { return nil }

        let meters = hud.nextTurnDistanceMeters
        guard meters.isFinite, meters >= 0 else { return nil }

        step = hud.stepIndex

        if hud.maneuver == .arrive {
            guard !arrivalAnnounced else { return nil }
            arrivalAnnounced = true
            return VoiceAnnouncement(text: Self.arrivingText(), tier: nil, priority: .normal)
        }

        guard let tier = VoiceAnnounceTier.tier(forMeters: meters) else { return nil }
        // 简洁档完全不播 500 米提前提示。
        if tier == .fiveHundred, !density.includesFiveHundredCue { return nil }

        // Consume every farther band so that unlocking the phone after a gap cannot replay a
        // "in 500 meters" line while the rider is already 50 m away.
        for farther in VoiceAnnounceTier.allCases where farther < tier {
            spoken.insert(VoiceAnnounceKey(epoch: epoch, step: step, tier: farther.rawValue))
        }

        let key = VoiceAnnounceKey(epoch: epoch, step: step, tier: tier.rawValue)
        guard !spoken.contains(key) else { return nil }
        spoken.insert(key)

        // Too soon after the previous ordinary cue: mark this band as spoken so it does not fire
        // later at a stale distance, but stay silent now.
        if now - lastNormalCueAt < density.minGapSeconds { return nil }
        lastNormalCueAt = now

        return VoiceAnnouncement(
            text: Self.turnText(for: tier, meters: meters, hud: hud),
            tier: tier,
            priority: .normal
        )
    }

    // MARK: - Text generation

    /// Turn wording. Never uses `instructionText`: Amap's original sentence embeds the distance of
    /// planning time and is far too long to finish between two bands.
    ///
    /// The 500 m band stays short (action only); the road name is added from 200 m inwards, so a
    /// long ride does not repeat the same verbose sentence at every junction.
    static func turnText(for tier: VoiceAnnounceTier, meters: Double, hud: NavigationHUDState) -> String {
        let action = hud.maneuver.shortChineseAction
        if tier == .fiveHundred { return "前方 " + distanceText(meters) + action }
        return "前方 " + distanceText(meters) + action + roadTail(hud)
    }

    /// Road names are only appended when short and when the maneuver is an actual turn.
    static func roadTail(_ hud: NavigationHUDState) -> String {
        let road = hud.nextRoadName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hud.maneuver != .straight, !road.isEmpty, road.count <= 12 else { return "" }
        return "，进入" + road
    }

    /// Deterministic spoken distance. Deliberately differs from the on-screen summary formatter,
    /// whose `max(5, …)` floor produces "in 5 meters" while the rider is already at 3 meters.
    static func distanceText(_ meters: Double) -> String {
        guard meters.isFinite, meters >= 0 else { return "" }
        if meters >= 1000 { return String(format: "%.1f 公里", (meters / 100.0).rounded() / 10.0) }
        if meters >= 500 { return "\(Int((meters / 50.0).rounded()) * 50) 米" }
        if meters >= 100 { return "\(Int((meters / 10.0).rounded()) * 10) 米" }
        return "\(max(10, Int((meters / 10.0).rounded()) * 10)) 米"
    }

    /// Fixed wording on purpose: a long POI name would push the line past the few seconds available
    /// between the 50 m band and the junction.
    static func arrivingText() -> String { "即将到达目的地" }

    // MARK: - Event wording (single source of truth for all Chinese strings)

    public static func planningSucceeded(destination: String, totalMeters: Double) -> VoiceAnnouncement {
        VoiceAnnouncement(
            text: "已为您规划到\(destination)的路线，全程\(routeDistanceText(totalMeters))",
            tier: nil,
            priority: .high
        )
    }

    public static func planningFailed() -> VoiceAnnouncement {
        VoiceAnnouncement(text: "路线规划失败，请检查网络后重试", tier: nil, priority: .high)
    }

    public static func rerouting() -> VoiceAnnouncement {
        VoiceAnnouncement(text: "已偏航，正在重新规划路线", tier: nil, priority: .high)
    }

    public static func rerouteSucceeded(destination: String) -> VoiceAnnouncement {
        VoiceAnnouncement(text: "已重新规划路线，继续前往\(destination)", tier: nil, priority: .high)
    }

    public static func arrived() -> VoiceAnnouncement {
        VoiceAnnouncement(text: "已到达目的地，导航结束", tier: nil, priority: .high)
    }

    /// Settings-page preview: a representative 200 m cue, road name included.
    public static func sample() -> VoiceAnnouncement {
        VoiceAnnouncement(text: "前方 200 米左转，进入望京街", tier: .twoHundred, priority: .high)
    }

    /// Whole-route distance for the start announcement; always kilometres with one decimal.
    static func routeDistanceText(_ meters: Double) -> String {
        guard meters.isFinite, meters > 0 else { return "未知距离" }
        return String(format: "%.1f 公里", (meters / 100.0).rounded() / 10.0)
    }
}
