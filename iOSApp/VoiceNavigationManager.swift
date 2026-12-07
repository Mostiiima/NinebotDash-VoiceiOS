// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

#if os(iOS)
import AVFoundation
import Foundation

/// Speaks the turn-by-turn lines produced by `VoiceAnnouncementPlanner`.
///
/// Responsibility split:
/// - `VoiceAnnouncementPlanner` (Core, pure) decides *what* to say and *when*;
/// - this class only owns the synthesizer, the playback queue and the audio session hand-off.
///
/// Queue discipline: `AVSpeechSynthesizer` already has an internal queue, so this class keeps a
/// *priority* queue of its own and always interrupts before speaking. `didFinish` and `didCancel`
/// both arrive asynchronously and out of order relative to each other, therefore ownership is
/// decided by utterance **object identity**, never by a bare `isSpeaking` flag.
@MainActor
final class VoiceNavigationManager: NSObject {

    /// Mirrors the user setting. When turned off, everything is flushed immediately.
    var isEnabled: Bool = false {
        didSet { if !isEnabled { stopAndClear() } }
    }

    /// 0…1, relative to the system volume.
    var volume: Float = 0.8
    /// `AVSpeechUtterance` rate; ~0.51 reads naturally at riding speed.
    var rate: Float = 0.51

    /// 播报频次（简洁 / 标准 / 详细）。改动立即生效，无需重启导航。
    var density: VoiceAnnounceDensity = .standard {
        didSet { planner.density = density }
    }

    var onLog: ((String) -> Void)?

    private let synthesizer = AVSpeechSynthesizer()
    private var voice: AVSpeechSynthesisVoice?
    private var planner = VoiceAnnouncementPlanner()

    private struct PendingSpeech {
        let utterance: AVSpeechUtterance
        let priority: VoiceAnnouncePriority
    }

    /// Upper bound on queued lines; see `speak(_:priority:)`.
    private static let maxQueueDepth = 3

    private var current: PendingSpeech?
    private var queue: [PendingSpeech] = []
    private var sessionActive = false
    /// `(epoch, destination)` of the last arrival announcement, so the two pipeline paths
    /// (live render + on-demand snapshot) cannot double-announce.
    private var lastArrivalKey: String?
    private var observers: [NSObjectProtocol] = []

    override init() {
        super.init()
        synthesizer.delegate = self
        voice = Self.resolveVoice()
        registerAudioObservers()
    }

    deinit {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    // MARK: - Session lifecycle

    /// Enables/disables speaking for the current navigation session.
    func setSessionActive(_ active: Bool) {
        guard sessionActive != active else { return }
        sessionActive = active
        if !active { stopAndClear() }
    }

    /// Route became available (first plan or successful reroute).
    func beginSession(destination: String, totalMeters: Double, isReroute: Bool) {
        sessionActive = true
        lastArrivalKey = nil
        planner.beginRoute()
        if isReroute {
            announce(VoiceAnnouncementPlanner.rerouteSucceeded(destination: destination))
        } else {
            announce(VoiceAnnouncementPlanner.planningSucceeded(destination: destination, totalMeters: totalMeters))
        }
    }

    /// Navigation session ended (stopped, failed or arrived).
    ///
    /// - Parameter keepSpeaking: arrival is announced moments before the session is torn down;
    ///   hard-stopping here would cut the "已到达目的地" line mid-word. When true the queue is
    ///   flushed but the line already in progress is allowed to finish.
    func endSession(keepSpeaking: Bool = false) {
        sessionActive = false
        planner.endRoute()
        lastArrivalKey = nil
        if keepSpeaking {
            queue.removeAll()
            if current == nil && !synthesizer.isSpeaking {
                AudioSessionCoordinator.shared.setSpeechActive(false)
            }
        } else {
            stopAndClear()
        }
    }

    // MARK: - Inputs

    /// One HUD sample (~0.6 s cadence). Delegates all decisions to the planner.
    func consumeHUD(_ hud: NavigationHUDState) {
        guard isEnabled, sessionActive, !hud.isDemoRoute else { return }
        guard let line = planner.plan(hud: hud, now: ProcessInfo.processInfo.systemUptime) else { return }
        speak(line.text, priority: line.priority)
    }

    /// Arrival is announced by the controller *before* it tears the session down.
    func announceArrival(destination: String) {
        guard isEnabled, sessionActive else { return }
        let key = "\(planner.epoch)|\(destination)"
        guard lastArrivalKey != key else { return }
        lastArrivalKey = key
        speak(VoiceAnnouncementPlanner.arrived().text, priority: .high)
    }

    /// Announces a pre-built event line (reroute, planning failure, …).
    func announce(_ announcement: VoiceAnnouncement) {
        guard isEnabled, sessionActive else { return }
        speak(announcement.text, priority: announcement.priority)
    }

    /// Settings-page preview; works even when no navigation session is running.
    func playSample() {
        speak(VoiceAnnouncementPlanner.sample().text, priority: .high)
    }

    /// Stops immediately and drops everything queued.
    func stopAndClear() {
        queue.removeAll()
        current = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        AudioSessionCoordinator.shared.setSpeechActive(false)
    }

    // MARK: - Queue

    private func speak(_ text: String, priority: VoiceAnnouncePriority) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let utterance = makeUtterance(trimmed)
        let pending = PendingSpeech(utterance: utterance, priority: priority)

        // Pre-empt a lower-priority line that is currently speaking.
        if let current, priority > current.priority {
            queue.removeAll { $0.priority < priority }
            synthesizer.stopSpeaking(at: .immediate)
            self.current = pending
            startSpeech(pending)
            return
        }
        // Nothing speaking: go straight out.
        if current == nil && !synthesizer.isSpeaking {
            current = pending
            startSpeech(pending)
            return
        }
        // Otherwise queue. The backlog is bounded: drop stale low-priority items first, and if the
        // queue is still full drop the oldest entry so a fast-moving route cannot build a backlog
        // that keeps talking after the turn is already behind the rider.
        if queue.count >= Self.maxQueueDepth {
            queue.removeAll { $0.priority < priority }
            while queue.count >= Self.maxQueueDepth {
                queue.removeFirst()
            }
        }
        queue.append(pending)
    }

    private func startSpeech(_ pending: PendingSpeech) {
        AudioSessionCoordinator.shared.setSpeechActive(true)
        synthesizer.speak(pending.utterance)
    }

    /// Advances the queue. `utterance` must be the line that actually finished or was cancelled;
    /// anything else is a late callback from a pre-empted line and is ignored.
    private func advance(from utterance: AVSpeechUtterance) {
        guard let current, current.utterance === utterance else { return }
        self.current = nil

        if !queue.isEmpty {
            let next = queue.removeFirst()
            self.current = next
            startSpeech(next)
            return
        }
        AudioSessionCoordinator.shared.setSpeechActive(false)
    }

    // MARK: - Utterance construction

    private func makeUtterance(_ text: String) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = rate
        utterance.volume = max(0.0, min(1.0, volume))
        utterance.pitchMultiplier = 1.0
        utterance.preUtteranceDelay = 0
        utterance.postUtteranceDelay = 0.05
        return utterance
    }

    /// Picks the best installed zh-CN voice. High-quality voices usually are *not* installed, so the
    /// fallback path is the normal one; failing to find any Chinese voice is logged, never alerted.
    private static func resolveVoice() -> AVSpeechSynthesisVoice? {
        let chinese = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix("zh") }
        let ranked = chinese.sorted { lhs, rhs in
            if lhs.quality.rawValue != rhs.quality.rawValue {
                return lhs.quality.rawValue > rhs.quality.rawValue
            }
            return lhs.language < rhs.language
        }
        if let zhCN = ranked.first(where: { $0.language == "zh-CN" }) ?? ranked.first {
            return zhCN
        }
        return AVSpeechSynthesisVoice(language: "zh-CN")
    }

    // MARK: - Audio session notifications

    private func registerAudioObservers() {
        let center = NotificationCenter.default
        let interruption = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in self?.handleInterruption(note) }
        }
        let routeChange = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in self?.handleRouteChange(note) }
        }
        observers = [interruption, routeChange]
    }

    private func handleInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            // A call arrived. Stopping explicitly (rather than only clearing `current`) matters:
            // otherwise the interrupted utterance is later cancelled while `current == nil`, and
            // `advance(from:)` returns early without ever releasing the ducked session.
            stopAndClear()
            onLog?("来电打断，已暂停语音导航播报")
        case .ended:
            // The next HUD tick resumes guidance; nothing to restart because lines are event-driven.
            AudioSessionCoordinator.shared.setSpeechActive(false)
            onLog?("通话结束，语音导航恢复")
        @unknown default:
            break
        }
    }

    private func handleRouteChange(_ notification: Notification) {
        guard let info = notification.userInfo,
              let raw = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
        // Our own `.duckOthers` toggle also produces .categoryChange; only react to real device swaps.
        guard reason == .oldDeviceUnavailable || reason == .newDeviceAvailable else { return }
        onLog?("音频输出设备已切换，语音将通过当前设备播放")
    }
}

// MARK: - AVSpeechSynthesizerDelegate

extension VoiceNavigationManager: AVSpeechSynthesizerDelegate {
    /// Delegate callbacks are delivered off the main thread; hop back before touching state.
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.advance(from: utterance) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        // A pre-empted line reports cancellation here *after* the replacement already started;
        // `advance(from:)` discards it because the object identity no longer matches.
        Task { @MainActor [weak self] in self?.advance(from: utterance) }
    }
}
#endif
