import Observation

/// The app supplies the system adapter. Submissions and cancellations are
/// synchronous on the main actor, even though their results arrive later.
@MainActor
public protocol RestNotificationCenter: AnyObject {
    func requestPermission() async throws
    func permission() async -> RestAlerts.State
    func pendingKey() async -> String?
    func deliveredKeys() async -> Set<String>
    func cancelPending()
    func clearDelivered()
    func submit(key: String, afterMs: Int64, failed: @escaping @MainActor @Sendable () -> Void)
}

@MainActor @Observable
public final class RestAlerts {
    public enum State: Sendable { case available, enabled, denied, failed }
    public private(set) var state: State = .available
    public private(set) var observed: WorkoutRest?
    public var onExpiry: (@MainActor (WorkoutRest) -> Void)?

    private let center: any RestNotificationCenter
    private let now: () -> Int64
    private var current: WorkoutRest?
    private var pausedAt: Int64?
    private var resuming = false
    private var revision = 0
    // Refreshes invalidate scheduling decisions. A delivery remains evidence
    // across those refreshes until this particular rest is retired.
    private var identity = 0
    private var delivery: Task<Void, Never>?

    public init(center: any RestNotificationCenter, now: @escaping () -> Int64) {
        self.center = center
        self.now = now
    }

    public func enable() async {
        let expected = revision
        do {
            try await center.requestPermission()
            // The prompt may itself cause a foreground transition. Re-read
            // permission for the latest state, including a paused workout.
            await refresh().value
        } catch {
            if revision == expected { state = .failed }
        }
    }

    /// Pass the rest even while paused. A committed expiry, replacement or
    /// removal retires its evidence. A cold launch must first inspect delivery.
    @discardableResult
    public func update(_ rest: WorkoutRest?, pausedAt: Int64? = nil) -> Task<Void, Never> {
        let next = rest?.isExpired == true ? nil : rest
        let retired = next == nil || (current != nil && current != next)
        if retired || pausedAt != nil { center.cancelPending() }
        if retired { center.clearDelivered() }
        if current != next {
            identity += 1
            delivery = nil
            observed = nil
        }
        current = next
        self.pausedAt = pausedAt
        resuming = false
        return refresh()
    }

    /// Invalidate callbacks from the previous visit without discarding
    /// evidence its owner may still need when they return.
    public func leaveSpace() {
        identity += 1
        revision += 1
        current = nil
        pausedAt = nil
        observed = nil
        delivery = nil
        resuming = false
        center.cancelPending()
    }

    /// Freeze at the tap, before awaiting the writer. A failed pause restores
    /// the previous snapshot and reconciles the cancelled request.
    public func beginPause(at instant: Int64) {
        revision += 1
        pausedAt = instant
        center.cancelPending()
        if let rest = current { tick(rest, at: instant) }
    }

    /// Drain any read which already captured a delivery, then check again
    /// after cancellation. Do not start another read during the resume write.
    public func beginResume() async {
        revision += 1
        resuming = true
        if let rest = current { await checkDelivery(rest) }
    }

    private func checkDelivery(_ rest: WorkoutRest) async {
        let prior = delivery
        let token = identity
        let read = Task {
            await prior?.value
            guard token == identity, observed == nil else { return }
            let keys = await center.deliveredKeys()
            if token == identity, keys.contains(rest.alertKey) { complete(rest) }
        }
        delivery = read
        await read.value
    }

    public func tick(_ rest: WorkoutRest, at instant: Int64) {
        guard (pausedAt ?? instant) >= rest.deadline else { return }
        complete(rest)
    }

    private func complete(_ rest: WorkoutRest) {
        guard current == rest, observed == nil else { return }
        observed = rest
        // Keep delivery evidence until the SQLite commit. A failed write
        // must not let a later refresh schedule this rest again.
        center.cancelPending()
        onExpiry?(rest)
    }

    @discardableResult
    public func refresh() -> Task<Void, Never> {
        revision += 1
        let expected = revision
        if let rest = current { tick(rest, at: now()) }
        return Task {
            let permission = await center.permission()
            guard revision == expected else { return }
            state = permission
            guard let rest = current, observed == nil, !resuming else { return }

            let pending = pausedAt == nil ? await center.pendingKey() : nil
            guard revision == expected, observed == nil else { return }
            await checkDelivery(rest)
            guard revision == expected, observed == nil, pausedAt == nil else { return }
            let instant = now()
            if instant >= rest.deadline {
                complete(rest)
                return
            }
            switch RestAlertAction.reconcile(rest: rest, at: instant, authorized: permission == .enabled,
                                             pending: pending) {
            case .keep: break
            case .cancel: center.cancelPending()
            case .schedule(let key, let remaining):
                center.submit(key: key, afterMs: remaining) { [weak self] in
                    guard let self, self.revision == expected, self.observed == nil else { return }
                    self.state = .failed
                }
            }
        }
    }
}
