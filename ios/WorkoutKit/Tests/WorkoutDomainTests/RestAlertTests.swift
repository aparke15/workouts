import XCTest
@testable import WorkoutDomain
@testable import WorkoutStore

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
        await alerts.update(first, pausedAt: 1000).value
        XCTAssertEqual(alerts.state, .available)
        await alerts.enable()
        XCTAssertEqual(alerts.state, .denied)
        gate.resume()
        await old.value
        XCTAssertEqual(alerts.state, .denied)
        XCTAssertEqual(center.calls, [.cancel])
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

private enum Interrupted: Error { case write }

private func fixtureStore() async throws -> (URL, WorkoutStore, WorkoutSession) {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    let file = url.appending(path: "timing.sqlite")
    let store = try WorkoutStore(url: file)
    let stamp = TrainingWrite(at: 1000, ids: Counter(offset: 0))
    let session = try await store.command(in: .local) { tx in
        let program = try tx.createProgram(name: "Training", weeks: 1, stamp)
        try tx.activate(program, stamp)
        let day = try tx.addDay(program: program, name: "Pull", stamp)
        let ex = try tx.addExercise(program: program, day: day, input: [
            "name": "Row", "metric": "weight_reps", "defaultSets": 2, "restSeconds": 60,
            "repRange": "8-12", "startWeight": 20,
            "progression": ["type": "double_progression", "unit": "kg", "increment": 2],
        ], stamp)
        try tx.startWorkout(program: program, day: day, week: 1, stamp)
        try tx.logSet(plan: SlotID.plan(ex, week: 1, set: 1), weight: 20, reps: 10, stamp)
        return try XCTUnwrap(tx.session())
    }
    return (file, store, session)
}

@MainActor
private func change(_ action: PauseChange?, alerts: RestAlerts, store: WorkoutStore, previous: WorkoutSession,
                    hold: Gate? = nil, fail: Bool = false) async throws -> WorkoutSession {
    let stamp = TrainingWrite(at: action == .pause ? 31_000 : 151_000, ids: Counter(offset: 20))
    let pending = alerts.startChange(previous: previous, change: action, at: stamp.at) { observed in
        if fail && action == .resume { XCTAssertNotNil(observed) }
        if let hold {
            XCTAssertNil(observed)
            await hold.block()
        }
        return try await store.command(in: .local) { tx in
            if let observed { try tx.expireRest(observed) }
            switch action {
            case .pause: try tx.pauseWorkout(stamp)
            case .resume: try tx.resumeWorkout(stamp)
            case nil: break
            }
            if fail { throw Interrupted.write }
            return try tx.trainingSnapshot()
        }
    }
    let snapshot = try await pending.value
    return try XCTUnwrap(snapshot.session)
}

extension RestAlertTests {
    @MainActor
    func testPauseFreezesBeforeWriterTaskCanStart() async throws {
        let (file, store, session) = try await fixtureStore()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let rest = try XCTUnwrap(session.rest)
        let alerts = RestAlerts(center: FakeCenter(), now: { 60_999 })
        await alerts.update(rest).value
        let stamp = TrainingWrite(at: 60_999, ids: Counter(offset: 20))
        let pending = alerts.startChange(previous: session, change: .pause, at: stamp.at) { observed in
            XCTAssertNil(observed)
            return try await store.command(in: .local) { tx in
                if let observed { try tx.expireRest(observed) }
                try tx.pauseWorkout(stamp)
                return try tx.trainingSnapshot()
            }
        }
        // No await between the production tap handler and the deadline tick.
        alerts.tick(rest, at: 61_000)
        XCTAssertNil(alerts.observed)
        let snapshot = try await pending.value
        let paused = try XCTUnwrap(snapshot.session)
        XCTAssertEqual(paused.pausedAt, stamp.at)
        XCTAssertEqual(paused.rest?.remainingMs(at: stamp.at), 1)
        let resumed = try await change(.resume, alerts: alerts, store: store, previous: paused)
        XCTAssertEqual(resumed.rest?.deadline, 151_001)
    }

    @MainActor
    func testResumeDrainsDeliveryAlreadyReadWhilePaused() async {
        let center = FakeCenter()
        let alerts = RestAlerts(center: center, now: { 31_000 })
        let read = Gate()
        center.delivered = [first.alertKey]
        center.deliveryGate = read
        let refresh = alerts.update(first, pausedAt: 31_000)
        await read.waitForRead()
        center.delivered.removeAll()
        // Both calls are main-actor isolated. Enter beginResume directly so
        // the release cannot run before it suspends on the delivery read.
        Task { @MainActor in read.resume() }
        await alerts.beginResume()
        XCTAssertEqual(alerts.observed, first)
        await refresh.value
        XCTAssertNil(center.pending)
    }

    @MainActor
    func testCapturedDeliverySurvivesPauseAndBlocksResumeThroughFailedWrite() async throws {
        let (file, store, session) = try await fixtureStore()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let rest = try XCTUnwrap(session.rest)
        let center = FakeCenter()
        let alerts = RestAlerts(center: center, now: { 31_000 })
        let read = Gate()
        center.delivered = [rest.alertKey]
        center.deliveryGate = read
        let old = alerts.update(rest)
        await read.waitForRead()
        let paused = try await change(.pause, alerts: alerts, store: store, previous: session)
        XCTAssertEqual(paused.rest, rest)
        XCTAssertEqual(center.delivered, [rest.alertKey])
        XCTAssertNil(center.pending)
        // Only the suspended response still knows about this delivery.
        center.delivered.removeAll()
        // Delivery may reach the coordinator before or during the writer task.
        Task { @MainActor in read.resume() }
        do {
            _ = try await change(.resume, alerts: alerts, store: store, previous: paused, fail: true)
            XCTFail("Resume should roll back")
        } catch Interrupted.write {}
        await old.value
        XCTAssertEqual(alerts.observed, rest)
        let retry = try WorkoutStore(url: file)
        let original = try await retry.command(in: .local) { try $0.session() }
        XCTAssertEqual(original, paused)
        _ = try await change(.resume, alerts: alerts, store: retry, previous: paused)
        let reopened = try WorkoutStore(url: file)
        let saved = try await reopened.command(in: .local) { try XCTUnwrap($0.session()) }
        XCTAssertNil(saved.pausedAt)
        XCTAssertEqual(saved.rest?.isExpired, true)
        await alerts.update(saved.rest).value
        XCTAssertFalse(center.calls.contains { if case .add = $0 { true } else { false } })
    }

    @MainActor
    func testDeliveryAfterPauseCapturedInputsIsFlushedWhilePausedAndOnColdLaunch() async throws {
        for coldLaunch in [false, true] {
            let (file, store, session) = try await fixtureStore()
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            let rest = try XCTUnwrap(session.rest)
            let center = FakeCenter()
            let alerts = RestAlerts(center: center, now: { 31_000 })
            let read = Gate(), write = Gate()
            center.delivered = [rest.alertKey]
            center.deliveryGate = read
            let old = alerts.update(rest)
            await read.waitForRead()
            // The model is busy. The observation must survive the committed
            // pause snapshot even though this write already captured nil.
            let pause = Task { @MainActor in
                try await change(.pause, alerts: alerts, store: store, previous: session, hold: write)
            }
            await write.waitForRead()
            read.resume()
            await old.value
            XCTAssertEqual(alerts.observed, rest)
            write.resume()
            let paused = try await pause.value
            XCTAssertEqual(alerts.observed, rest)
            XCTAssertEqual(center.delivered, [rest.alertKey])
            let writer = try WorkoutStore(url: file)
            let recovered = coldLaunch ? RestAlerts(center: center, now: { 145_000 }) : alerts
            let loaded = try await writer.command(in: .local) { try XCTUnwrap($0.session()) }
            XCTAssertEqual(loaded, paused)
            await recovered.update(loaded.rest, pausedAt: loaded.pausedAt).value
            XCTAssertEqual(recovered.observed, rest)
            do {
                _ = try await change(nil, alerts: recovered, store: writer, previous: loaded, fail: true)
                XCTFail("Expiry should roll back")
            } catch Interrupted.write {}
            XCTAssertEqual(center.delivered, [rest.alertKey])
            let expired = try await change(nil, alerts: recovered, store: writer, previous: loaded)
            XCTAssertEqual(expired.rest?.isExpired, true)
            XCTAssertTrue(center.delivered.isEmpty)
            let reopened = try WorkoutStore(url: file)
            let resumed = try await change(.resume, alerts: recovered, store: reopened, previous: expired)
            await recovered.refresh().value
            XCTAssertEqual(resumed.rest?.isExpired, true)
            XCTAssertFalse(center.calls.contains { if case .add = $0 { true } else { false } })
        }
    }

    @MainActor
    func testOldVisitDeliveryCannotExpireAnIdenticalRest() async {
        let center = FakeCenter()
        let alerts = RestAlerts(center: center, now: { 31_000 })
        let gate = Gate()
        center.deliveryGate = gate
        center.delivered = [first.alertKey]
        let old = alerts.update(first)
        await gate.waitForRead()
        alerts.leaveSpace()
        XCTAssertEqual(center.delivered, [first.alertKey])
        center.delivered.removeAll()
        await alerts.update(first, pausedAt: 31_000).value
        gate.resume()
        await old.value
        XCTAssertNil(alerts.observed)
        XCTAssertNil(center.pending)
    }

    @MainActor
    func testColdPausedRestIgnoresWallTimeAndSchedulesOnlyRemainingTime() async throws {
        let (file, store, session) = try await fixtureStore()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let center = FakeCenter()
        center.pending = session.rest?.alertKey
        let original = RestAlerts(center: center, now: { 31_000 })
        await original.update(session.rest).value
        _ = try await change(.pause, alerts: original, store: store, previous: session)
        let reopened = try WorkoutStore(url: file)
        let paused = try await reopened.command(in: .local) { try XCTUnwrap($0.session()) }
        let alerts = RestAlerts(center: center, now: { 151_000 })
        await alerts.update(paused.rest, pausedAt: paused.pausedAt).value
        alerts.tick(try XCTUnwrap(paused.rest), at: 151_000)
        XCTAssertNil(alerts.observed)
        XCTAssertNil(center.pending)
        let resumed = try await change(.resume, alerts: alerts, store: reopened, previous: paused)
        await alerts.refresh().value
        let rest = try XCTUnwrap(resumed.runningRest)
        XCTAssertEqual(rest.deadline, 181_000)
        XCTAssertEqual(center.pending, rest.alertKey)
        XCTAssertEqual(center.calls.filter { if case .add = $0 { true } else { false } },
                       [.add(rest.alertKey, 30_000)])
    }
}

extension RestAlertTests {
    @MainActor
    func testDiscardRetiresUndoAndRestOnlyAfterCommit() async throws {
        try await checkRetirement(finishing: false)
    }

    @MainActor
    func testEarlyFinishRetiresUndoAndRestOnlyAfterCommit() async throws {
        try await checkRetirement(finishing: true)
    }

    @MainActor
    private func checkRetirement(finishing: Bool) async throws {
        let (file, store, session) = try await fixtureStore()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let target = try await store.command(in: .local) { try XCTUnwrap($0.trainingSnapshot().target) }
        let center = FakeCenter()
        let alerts = RestAlerts(center: center, now: { 2_000 })
        await alerts.update(session.rest).value
        let key = try XCTUnwrap(session.rest?.alertKey)
        XCTAssertEqual(center.pending, key)
        let stamp = TrainingWrite(at: 2_000, ids: Counter(offset: 50))
        for fail in [true, false] {
            let writer = try WorkoutStore(url: file)
            let pending = alerts.startChange(previous: session, change: nil, at: stamp.at) { _ in
                try await writer.command(in: .local) { tx in
                    XCTAssertEqual(try tx.session(), session)
                    XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM undo"), 1)
                    if finishing {
                        try tx.finishWorkout(stamp, target: target, skippingOpen: true)
                    } else {
                        try tx.discardWorkout(target, stamp)
                    }
                    if fail { throw Interrupted.write }
                    return try tx.trainingSnapshot()
                }
            }
            do {
                let snapshot = try await pending.value
                XCTAssertFalse(fail)
                XCTAssertNil(snapshot.session)
            } catch Interrupted.write {
                XCTAssertTrue(fail)
                XCTAssertEqual(center.pending, key)
                XCTAssertFalse(center.calls.contains(.cancel))
            }
        }
        XCTAssertNil(center.pending)
        XCTAssertNil(alerts.observed)
        XCTAssertEqual(center.calls.suffix(2), [.cancel, .clear])
        let reopened = try WorkoutStore(url: file)
        try await reopened.command(in: .local) { tx in
            XCTAssertNil(try tx.session())
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM undo"), 0)
            XCTAssertEqual(try tx.db.integer("SELECT count(*) FROM records WHERE kind = 'workouts'"), finishing ? 1 : 0)
            XCTAssertEqual(try tx.db.integer("""
                SELECT count(*) FROM records WHERE kind = 'setLogs' AND deleted_at IS NULL AND pending IS NOT NULL
                """), finishing ? 2 : 0)
            XCTAssertEqual(try tx.db.integer("""
                SELECT count(*) FROM records WHERE kind = 'setLogs' AND deleted_at = 2000 AND pending IS NOT NULL
                """), finishing ? 0 : 1)
        }
    }
}
