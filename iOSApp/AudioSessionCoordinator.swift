// Copyright (c) 2026 Fancy (zyfzsi) <https://github.com/zyfzsi/NinebotDash>
// SPDX-License-Identifier: GPL-3.0-only
// Licensed under the GNU General Public License v3.0 with additional terms under Section 7 (see NOTICE).

#if os(iOS)
import AVFoundation
import Foundation

/// The single entry point for every `AVAudioSession` mutation in the app.
///
/// Two independent owners share one system-wide audio session:
/// - `BackgroundKeepAlive` keeps a sub-audible loop running so background rendering survives;
/// - `VoiceNavigationManager` speaks turn-by-turn guidance.
///
/// Owning category/activation in one place prevents them from fighting each other. While speech is
/// wanted the category is `.playback` with `.duckOthers` so the rider's music is briefly lowered
/// instead of being drowned out by it; otherwise the session falls back to `.mixWithOthers`.
///
/// A deliberate deviation from the design spec: the coordinator is a plain thread-safe class rather
/// than `@MainActor`, because `BackgroundKeepAlive.deinit` must be able to release the session and a
/// deinit cannot hop to the main actor. Every mutation is serialized on a private queue instead.
final class AudioSessionCoordinator {
    static let shared = AudioSessionCoordinator()

    /// Diagnostic sink; never carries audio content.
    var onLog: ((String) -> Void)?

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "NinebotDash.audio.session", qos: .userInitiated)
    private var keepAliveWanted = false
    private var speechWanted = false
    private var speechRestoreWork: DispatchWorkItem?
    /// Last successfully applied (keepAlive, speech) pair, used to suppress redundant syscalls.
    private var appliedState: (keepAlive: Bool, speech: Bool)?

    private init() {}

    // MARK: - Owners

    /// Called by `BackgroundKeepAlive` when its loop starts or stops.
    func setKeepAliveActive(_ active: Bool) {
        lock.lock()
        let changed = keepAliveWanted != active
        keepAliveWanted = active
        lock.unlock()
        guard changed else { return }
        apply(reason: active ? "保活音频开启" : "保活音频关闭")
    }

    /// Called by `VoiceNavigationManager` immediately before and after speaking.
    ///
    /// Deactivation is delayed so back-to-back announcements do not toggle the category repeatedly.
    func setSpeechActive(_ active: Bool) {
        if active {
            lock.lock()
            speechRestoreWork?.cancel()
            speechRestoreWork = nil
            let changed = !speechWanted
            speechWanted = true
            lock.unlock()
            guard changed else { return }
            apply(reason: "语音播报开始")
        } else {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lock.lock()
                self.speechRestoreWork = nil
                let changed = self.speechWanted
                self.speechWanted = false
                self.lock.unlock()
                guard changed else { return }
                self.apply(reason: "语音播报结束")
            }
            lock.lock()
            speechRestoreWork?.cancel()
            speechRestoreWork = work
            lock.unlock()
            queue.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
    }

    // MARK: - Application

    private func apply(reason: String) {
        queue.async { [weak self] in
            self?.applyNow(reason: reason)
        }
    }

    private func applyNow(reason: String) {
        lock.lock()
        let keepAlive = keepAliveWanted
        let speech = speechWanted
        let previous = appliedState
        lock.unlock()

        // Nothing to change: avoid a needless category change (which also fires a route-change notification).
        if let previous, previous.keepAlive == keepAlive, previous.speech == speech { return }

        let session = AVAudioSession.sharedInstance()
        let wantsActive = keepAlive || speech
        let options: AVAudioSession.CategoryOptions = speech
            ? [.mixWithOthers, .duckOthers]
            : [.mixWithOthers]

        do {
            if wantsActive {
                try session.setCategory(.playback, mode: .default, options: options)
                try session.setActive(true)
            } else {
                try session.setActive(false, options: .notifyOthersOnDeactivation)
            }
            lock.lock()
            appliedState = (keepAlive, speech)
            lock.unlock()
        } catch {
            // Never leave a stale cache behind on failure: the next request must retry.
            lock.lock()
            appliedState = nil
            lock.unlock()
            onLog?("音频会话配置失败（\(reason)）：\(error.localizedDescription)")
        }
    }
}
#endif
