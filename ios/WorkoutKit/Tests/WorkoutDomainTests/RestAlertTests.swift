import XCTest
@testable import WorkoutDomain

@MainActor
private final class FakeCenter: RestNotificationCenter {
    enum Operation: Equatable { case cancel, clear, add(String, Int64) }
    var calls = [Operation]()
    var status: RestAlerts.State = .enabled
    var pending: String?
    var delivered = Set<String>()
    var permissionGate: Gate?
    var pendingGate: Gate?
    var deliveryGate: Gate?
    var failSubmission: (@MainActor @Sendable () -> Void)?

    func permission() async -> RestAlerts.State {
        let result = status
        let gate = permissionGate
        permissionGate = nil
        await gate?.block()
        return result
    }

    func pendingKey() async -> String? {
        let result = pending
        let gate = pendingGate
        pendingGate = nil
        await gate?.block()
        return result
    }

    func deliveredKeys() async -> Set<String> {
        let result = delivered
        let gate = deliveryGate
        deliveryGate = nil
        await gate?.block()
        return result
    }

    func requestPermission() async throws { status = .denied }
    func cancelPending() { calls.append(.cancel); pending = nil }
    func clearDelivered() { calls.append(.clear); delivered.removeAll() }
    func submit(key: String, afterMs: Int64, failed: @escaping @MainActor @Sendable () -> Void) {
        calls.append(.add(key, afterMs))
        pending = key
        failSubmission = failed
    }
}

/// Hold exactly one response after it has read the old state.
@MainActor
private final class Gate {
    private var release: CheckedContinuation<Void, Never>?
    private var started: CheckedContinuation<Void, Never>?

    func block() async {
        await withCheckedContinuation {
            release = $0
            started?.resume()
        }
    }

    func waitForRead() async {
        if release == nil { await withCheckedContinuation { started = $0 } }
    }

    func resume() { release?.resume() }
}

final class RestAlertTests: XCTestCase {
    private let first = WorkoutRest(sequence: 2, deadline: 60_000, label: "Row")
    private let next = WorkoutRest(sequence: 3, deadline: 120_000, label: "Row")

    @MainActor
    func testPausedPermissionAndLatePermissionAfterPause() async {
        let center = FakeCenter()
        let alerts = RestAlerts(center: center, now: { 1000 })
        let gate = Gate()
        center.permissionGate = gate
        let old = alerts.update(first)
        await gate.waitForRead()
        center.status = .available
        await alerts.update(nil).value
        XCTAssertEqual(alerts.state, .available)
        await alerts.enable()
        XCTAssertEqual(alerts.state, .denied)
        gate.resume()
        await old.value
        XCTAssertEqual(alerts.state, .denied)
        XCTAssertEqual(center.calls, [.cancel, .clear])
        center.status = .enabled
        await alerts.refresh().value
        XCTAssertEqual(alerts.state, .enabled)
        XCTAssertNil(center.pending)
    }

    @MainActor
    func testUndoWhileReadingPendingAndReplacementDuringDeliveryCheck() async {
        let center = FakeCenter()
        let alerts = RestAlerts(center: center, now: { 10_000 })
        let pending = Gate()
        center.pendingGate = pending
        let old = alerts.update(first)
        await pending.waitForRead()
        await alerts.update(nil).value
        pending.resume()
        await old.value
        XCTAssertNil(center.pending)
        XCTAssertEqual(center.calls, [.cancel, .clear])

        let delivery = Gate()
        center.deliveryGate = delivery
        center.delivered = [first.alertKey]
        let stale = alerts.update(first)
        await delivery.waitForRead()
        await alerts.update(next).value
        delivery.resume()
        await stale.value
        XCTAssertNil(alerts.observed)
        XCTAssertEqual(center.calls, [.cancel, .clear, .cancel, .clear, .add(next.alertKey, 110_000)])
    }

    @MainActor
    func testSubmissionOrderAndLateFailures() async throws {
        let center = FakeCenter()
        let alerts = RestAlerts(center: center, now: { 10_000 })
        await alerts.update(first).value
        let late = try XCTUnwrap(center.failSubmission)
        await alerts.refresh().value
        await alerts.update(next).value
        late()
        XCTAssertEqual(alerts.state, .enabled)
        XCTAssertEqual(center.calls, [.add(first.alertKey, 50_000), .cancel, .clear, .add(next.alertKey, 110_000)])
        let second = try XCTUnwrap(center.failSubmission)
        await alerts.update(nil).value
        second()
        XCTAssertEqual(alerts.state, .enabled)
        XCTAssertNil(center.pending)
        XCTAssertEqual(center.calls.suffix(2), [.cancel, .clear])
    }

    @MainActor
    func testDeliveryOnRelaunchBeforeDeadlineNeverReschedulesEvenDuringFailedSave() async {
        let center = FakeCenter()
        center.delivered = [first.alertKey]
        let alerts = RestAlerts(center: center, now: { 5000 })
        var events = [WorkoutRest]()
        alerts.onExpiry = { events.append($0) }
        await alerts.update(first).value
        await alerts.refresh().value
        XCTAssertEqual(events, [first])
        XCTAssertEqual(center.calls, [.cancel])
        XCTAssertEqual(center.delivered, [first.alertKey])
        await alerts.update(nil).value  // successful retry
        XCTAssertTrue(center.delivered.isEmpty)
        await alerts.update(next).value
        alerts.tick(first, at: first.deadline)
        XCTAssertEqual(events, [first])
        XCTAssertEqual(center.pending, next.alertKey)
    }

    @MainActor
    func testTickAndActivationConsumeExpiryOnlyOnce() async {
        for foreground in [true, false] {
            let center = FakeCenter()
            var now: Int64 = 59_999
            let alerts = RestAlerts(center: center, now: { now })
            var events = [WorkoutRest]()
            alerts.onExpiry = { events.append($0) }
            await alerts.update(first).value
            alerts.tick(first, at: now)
            XCTAssertTrue(events.isEmpty)
            now = 60_000
            if foreground { alerts.tick(first, at: now) }
            await alerts.refresh().value
            now = 10_000
            await alerts.refresh().value
            XCTAssertEqual(events, [first])
            XCTAssertEqual(center.calls, [.add(first.alertKey, 1), .cancel])
        }
    }
}
