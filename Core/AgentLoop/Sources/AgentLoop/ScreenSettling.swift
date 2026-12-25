import Foundation
import StardiveProtocol

/// Decides when the screen has stopped moving after a batch of actions, so the next look shows
/// the result and not an animation in flight.
public protocol ScreenSettling: Sendable {
    /// Returns once the screen has settled, or once the strategy gives up waiting. Throws only
    /// what `phone` or `clock` throw.
    func waitUntilSettled(phone: any PhoneControl, clock: any AgentClock) async throws

    /// Returns a look, with its image, at the settled screen. The default waits with
    /// `waitUntilSettled` and then looks; a strategy that can make the look part of the waiting
    /// saves a round trip to the phone.
    func settledLook(phone: any PhoneControl, clock: any AgentClock) async throws -> Observation

    /// Returns a look at the settled screen given the `previous` observation before the action,
    /// allowing adaptive strategies to return immediately in a single `observe` once the screen
    /// has visibly changed.
    func settledLook(after previous: Observation?, phone: any PhoneControl, clock: any AgentClock) async throws -> Observation
}

extension ScreenSettling {
    public func settledLook(phone: any PhoneControl, clock: any AgentClock) async throws -> Observation {
        try await waitUntilSettled(phone: phone, clock: clock)
        return try await phone.observe(includeImage: true)
    }

    public func settledLook(after previous: Observation?, phone: any PhoneControl, clock: any AgentClock) async throws -> Observation {
        try await settledLook(phone: phone, clock: clock)
    }
}

/// Settled means two consecutive element lists are equal.
///
/// Waits `pollInterval`, reads the elements without an image, and repeats until a read matches
/// the one before it or the next wait would end after `timeout`. The first wait gives the
/// screen time to start changing, so an action whose effect has not begun is not mistaken for
/// one that had none.
public struct ElementListSettling: ScreenSettling {
    public var timeout: TimeInterval
    public var pollInterval: TimeInterval
    /// When `true`, `settledLook` polls with `includeImage: false` while the screen is still
    /// animating and captures a single JPEG screenshot only once the layout stabilizes (or on
    /// timeout), avoiding repeated wasted screenshot captures during transitions.
    public var lightweightPolling: Bool
    /// When `true`, ASCII digits in `StaticText` labels are normalized during stability checks so
    /// ticking countdown timers or ad badges (e.g. "00:14:52" -> "00:14:51") do not spin settling
    /// all the way to `timeout`.
    public var ignoreTransientDigits: Bool

    public init(
        timeout: TimeInterval = 1.5,
        pollInterval: TimeInterval = 0.15,
        lightweightPolling: Bool = false,
        ignoreTransientDigits: Bool = false
    ) {
        self.timeout = timeout
        self.pollInterval = pollInterval
        self.lightweightPolling = lightweightPolling
        self.ignoreTransientDigits = ignoreTransientDigits
    }

    private struct SnapshotKey: Equatable {
        let elements: [ScreenElement]
        let appBundleID: String
        let keyboardVisible: Bool

        init(_ observation: Observation, ignoreTransientDigits: Bool) {
            if ignoreTransientDigits {
                self.elements = observation.elements.map { element in
                    guard element.kind == "StaticText",
                          element.label.unicodeScalars.contains(where: { $0.value >= 48 && $0.value <= 57 }) else {
                        return element
                    }
                    var copy = element
                    copy.label = Self.maskDigits(in: element.label)
                    return copy
                }
            } else {
                self.elements = observation.elements
            }
            self.appBundleID = observation.appBundleID
            self.keyboardVisible = observation.keyboardVisible
        }

        private static func maskDigits(in text: String) -> String {
            String(text.unicodeScalars.map { ($0.value >= 48 && $0.value <= 57) ? "#" : Character($0) })
        }
    }

    public func waitUntilSettled(phone: any PhoneControl, clock: any AgentClock) async throws {
        let deadline = clock.now().addingTimeInterval(timeout)
        var previous: SnapshotKey?
        while clock.now().addingTimeInterval(pollInterval) <= deadline {
            try await clock.sleep(seconds: pollInterval)
            let current = SnapshotKey(try await phone.observe(includeImage: false), ignoreTransientDigits: ignoreTransientDigits)
            if current == previous { return }
            previous = current
        }
    }

    /// Looks after one `pollInterval` and keeps that look if the screen state read straight
    /// after it is the same: most taps change the screen within that time or not at all, and
    /// then the look that confirms the screen is still is the look the model gets. Otherwise
    /// the screen was moving: with `lightweightPolling`, polls element trees without capturing
    /// wasted JPEGs until settled (or timeout), then captures one final screenshot.
    public func settledLook(phone: any PhoneControl, clock: any AgentClock) async throws -> Observation {
        let deadline = clock.now().addingTimeInterval(timeout)
        try await clock.sleep(seconds: pollInterval)
        if lightweightPolling {
            var previous = SnapshotKey(try await phone.observe(includeImage: false), ignoreTransientDigits: ignoreTransientDigits)
            while clock.now().addingTimeInterval(pollInterval) <= deadline {
                try await clock.sleep(seconds: pollInterval)
                let current = SnapshotKey(try await phone.observe(includeImage: false), ignoreTransientDigits: ignoreTransientDigits)
                if current == previous {
                    return try await phone.observe(includeImage: true)
                }
                previous = current
            }
            return try await phone.observe(includeImage: true)
        }
        var look = try await phone.observe(includeImage: true)
        var latest = SnapshotKey(try await phone.observe(includeImage: false), ignoreTransientDigits: ignoreTransientDigits)
        if latest == SnapshotKey(look, ignoreTransientDigits: ignoreTransientDigits) { return look }
        var looked = false
        while clock.now().addingTimeInterval(pollInterval) <= deadline {
            try await clock.sleep(seconds: pollInterval)
            look = try await phone.observe(includeImage: true)
            looked = true
            let current = SnapshotKey(look, ignoreTransientDigits: ignoreTransientDigits)
            if current == latest { return look }
            latest = current
        }
        // Out of time. Without a pass through the loop, the look is older than the last read.
        return looked ? look : try await phone.observe(includeImage: true)
    }
}

/// Fast single-pass settling: sleeps one short animation buffer (`delay`), then performs ONE
/// `observe(includeImage: true)` instead of polling the accessibility tree 3+ times per step.
/// If the page is still mid-transition and returned zero elements, retries once after `retryDelay`.
public struct SinglePassSettling: ScreenSettling {
    public var delay: TimeInterval
    public var retryDelay: TimeInterval

    public init(delay: TimeInterval = 0.22, retryDelay: TimeInterval = 0.30) {
        self.delay = delay
        self.retryDelay = retryDelay
    }

    public func waitUntilSettled(phone: any PhoneControl, clock: any AgentClock) async throws {
        if delay > 0 { try await clock.sleep(seconds: delay) }
    }

    public func settledLook(phone: any PhoneControl, clock: any AgentClock) async throws -> Observation {
        if delay > 0 { try await clock.sleep(seconds: delay) }
        let first = try await phone.observe(includeImage: true)
        if !first.elements.isEmpty || retryDelay <= 0 {
            return first
        }
        try await clock.sleep(seconds: retryDelay)
        return try await phone.observe(includeImage: true)
    }
}

/// Adaptive 1-or-2-pass settling optimized for iOS XCUITest IPC latency:
/// sleeps a short `initialDelay` (default 160ms), then takes ONE `observe(includeImage: true)`.
/// - If elements are present and the screen changed from `previous` (new app, keyboard state, or
///   controls) — or if `previous` is nil — returns immediately in 1 observe call (~600–900ms faster
///   than polling 3+ accessibility trees).
/// - If the screen is still identical to `previous` or returned zero elements (slow transition /
///   network spinner), waits `retryDelay` (default 240ms) and takes 1 retry observation.
public struct AdaptiveSettling: ScreenSettling {
    public var initialDelay: TimeInterval
    public var retryDelay: TimeInterval

    public init(initialDelay: TimeInterval = 0.16, retryDelay: TimeInterval = 0.24) {
        self.initialDelay = initialDelay
        self.retryDelay = retryDelay
    }

    public func waitUntilSettled(phone: any PhoneControl, clock: any AgentClock) async throws {
        if initialDelay > 0 { try await clock.sleep(seconds: initialDelay) }
    }

    public func settledLook(phone: any PhoneControl, clock: any AgentClock) async throws -> Observation {
        try await settledLook(after: nil, phone: phone, clock: clock)
    }

    public func settledLook(after previous: Observation?, phone: any PhoneControl, clock: any AgentClock) async throws -> Observation {
        if initialDelay > 0 { try await clock.sleep(seconds: initialDelay) }
        let first = try await phone.observe(includeImage: true)
        if !first.elements.isEmpty {
            guard let previous else { return first }
            // Treat tiny rubber-band bounce offsets with identical visible labels as not-yet-settled
            // so spring animations at list boundaries finish before we capture the resting frame.
            let changed = first.appBundleID != previous.appBundleID
                || first.keyboardVisible != previous.keyboardVisible
                || !first.sameLabelsWithinBounce(as: previous)
            if changed {
                return first
            }
        }
        guard retryDelay > 0 else { return first }
        try await clock.sleep(seconds: retryDelay)
        return try await phone.observe(includeImage: true)
    }
}
