import AVFoundation
import UIKit

/// One monitor per session. A stopped engine can leave a perfectly healthy speech
/// connection open, so network failures alone can't tell us when the mic is gone.
@MainActor
final class AudioInputMonitor {
    private let center: NotificationCenter
    private var observers: [NSObjectProtocol] = []
    private let pause: () -> Void
    private let resume: () async throws -> Void
    private let fail: (String) -> Void
    private let interruptionWatchdogDelay: Duration
    private var restart: Task<Void, Never>?
    private var interruptionWatchdog: Task<Void, Never>?
    private var interrupted = false
    private var lastCount = 0
    private var lastBuffer = ContinuousClock.now
    private var retried = false
    private(set) var paused = false

    /// When true (user or auto-mute intentionally paused audio capture), buffer-stall checks are skipped.
    var suppressWatchdog = false {
        didSet {
            if !suppressWatchdog {
                lastBuffer = .now
                retried = false
            }
        }
    }

    init(
        center: NotificationCenter = .default,
        interruptionWatchdogDelay: Duration = .seconds(2.5),
        engine: @escaping () -> AVAudioEngine?,
        pause: @escaping () -> Void,
        resume: @escaping () async throws -> Void,
        fail: @escaping (String) -> Void
    ) {
        self.center = center
        self.interruptionWatchdogDelay = interruptionWatchdogDelay
        self.pause = pause
        self.resume = resume
        self.fail = fail
        observe(AVAudioSession.didBecomeInactiveNotification) { monitor, notification in
            guard let context = notification.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext else { return }
            monitor.deactivated(by: context.source)
        }
        observe(AVAudioSession.resumptionRecommendationNotification) { monitor, notification in
            guard let context = notification.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext else { return }
            monitor.resumption(context.recommendation)
        }
        observe(AVAudioSession.routeChangeNotification) { monitor, notification in
            guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt else { return }
            switch AVAudioSession.RouteChangeReason(rawValue: raw) {
            case .newDeviceAvailable, .oldDeviceUnavailable, .routeConfigurationChange, .noSuitableRouteForCategory:
                monitor.recover()
            default: break
            }
        }
        observe(.AVAudioEngineConfigurationChange) { monitor, notification in
            guard let current = engine(), notification.object as? AVAudioEngine === current else { return }
            monitor.recover()
        }
        observe(AVAudioSession.mediaServicesWereResetNotification) { monitor, _ in monitor.recover() }
        // iOS frequently omits `resumptionRecommendationNotification` after another app (WeChat,
        // video players, Siri, etc.) transiently deactivates the audio session. Returning to the
        // foreground should immediately clear any stuck interrupted state and recover.
        observe(UIApplication.didBecomeActiveNotification) { monitor, _ in
            if monitor.interrupted || monitor.paused {
                monitor.forceRecover()
            }
        }
    }

    func deactivated(by source: AVAudioSession.DeactivationSource) {
        // Replacing our own tap deactivates the session too. Only the system can interrupt it.
        guard source == .system, !interrupted, !observers.isEmpty else { return }
        interrupted = true
        suspend()
        scheduleInterruptionWatchdog()
    }

    func resumption(_ recommendation: AVAudioSession.ResumptionRecommendation) {
        guard interrupted, !observers.isEmpty else { return }
        interrupted = false
        interruptionWatchdog?.cancel()
        interruptionWatchdog = nil
        if recommendation == .shouldResume {
            recover()
        } else {
            // Shortcuts/Siri handoffs frequently emit `.shouldNotResume` even after audio focus
            // is released moments later; try one gentle recovery before giving up.
            interruptionWatchdog = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, !Task.isCancelled, !self.observers.isEmpty else { return }
                self.interruptionWatchdog = nil
                if !AVAudioSession.sharedInstance().isOtherAudioPlaying {
                    self.recover()
                } else {
                    self.failed("麦克风被系统中断，请点击“开始说话”重新启动。")
                }
            }
        }
    }

    /// Forces recovery even if a prior system interruption never sent a resumption notification.
    func forceRecover() {
        guard !observers.isEmpty else { return }
        interrupted = false
        interruptionWatchdog?.cancel()
        interruptionWatchdog = nil
        retried = false
        recover()
    }

    private func scheduleInterruptionWatchdog() {
        interruptionWatchdog?.cancel()
        let delay = interruptionWatchdogDelay
        interruptionWatchdog = Task { [weak self] in
            // Poll gently so a missed iOS resumption notification never leaves the mic stuck forever.
            for _ in 0..<8 {
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled, !self.observers.isEmpty, self.interrupted else { return }
                if !AVAudioSession.sharedInstance().isOtherAudioPlaying {
                    self.interrupted = false
                    self.interruptionWatchdog = nil
                    self.recover()
                    return
                }
            }
        }
    }

    private func observe(_ name: Notification.Name, _ handle: @escaping (AudioInputMonitor, Notification) -> Void) {
        observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
            // Never tear down the engine on its internal notification thread.
            DispatchQueue.main.async {
                guard let self, !self.observers.isEmpty else { return }
                handle(self, note)
            }
        })
    }

    func check(buffers: Int, now: ContinuousClock.Instant = .now) {
        guard !paused, !suppressWatchdog, !observers.isEmpty else { return }
        if buffers != lastCount {
            lastCount = buffers
            lastBuffer = now
            retried = false
        } else if now - lastBuffer >= .seconds(2) {
            if retried {
                failed("未检测到麦克风音频，请检查输入设备后重新点击“开始说话”。")
            } else {
                retried = true
                recover()
            }
        }
    }

    private func suspend() {
        restart?.cancel()
        restart = nil
        paused = true
        pause()
    }

    private func recover() {
        guard !interrupted, restart == nil else { return }
        if !paused { suspend() }
        restart = Task { [weak self] in
            // A single route switch often posts several engine and session notifications.
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled else { return }
            do {
                try await resume()
                guard !Task.isCancelled else { return }
                lastBuffer = .now
                paused = false
                restart = nil
            } catch {
                guard !Task.isCancelled else { return }
                failed("无法重启麦克风：\(error.localizedDescription)")
            }
        }
    }

    private func failed(_ message: String) {
        stop()
        fail(message)
    }

    func stop() {
        observers.forEach(center.removeObserver)
        observers.removeAll()
        restart?.cancel()
        restart = nil
        interruptionWatchdog?.cancel()
        interruptionWatchdog = nil
    }
}
