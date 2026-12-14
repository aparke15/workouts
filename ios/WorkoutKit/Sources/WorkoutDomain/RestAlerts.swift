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
    private var revision = 0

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

    /// Pass only the running rest from a committed snapshot. Do not remove
    /// evidence of delivery on a cold launch with a live rest.
    @discardableResult
    public func update(_ next: WorkoutRest?) -> Task<Void, Never> {
        if next == nil || (current != nil && current != next) {
            center.cancelPending()
            center.clearDelivered()
        }
        if current != next { observed = nil }
        current = next
        return refresh()
    }

    public func tick(_ rest: WorkoutRest, at instant: Int64) {
        guard instant >= rest.deadline else { return }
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
            guard let rest = current, observed == nil else { return }

            let pending = await center.pendingKey()
            guard revision == expected, observed == nil else { return }
            let delivered = await center.deliveredKeys()
            guard revision == expected, observed == nil else { return }
            let instant = now()
            if delivered.contains(rest.alertKey) || instant >= rest.deadline {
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
