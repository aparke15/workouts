import XCTest
import WorkoutDomain
@testable import WorkoutStore

/// The facts behind the backup reminder (web src/db/backup.ts and
/// domain/backup.test.ts backupNudge).
final class BackupReminderTests: XCTestCase {
    private let day: Int64 = 86_400_000

    private func storeURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory.appending(path: "w.sqlite")
    }

    private func facts(_ store: WorkoutStore) async throws -> BackupFacts {
        let shown = try await store.shownSpace()
        return try await store.command(in: shown) { try $0.backupFacts() }
    }

    private func program(_ id: String, at: Int64, deleted: Bool = false) -> String {
        #"{"id":"\#(id)","name":"P","weeks":1,"isTemplate":false,"createdAt":\#(at),"updatedAt":\#(at)\#(deleted ? #","deletedAt":\#(at)"# : "")}"#
    }

    func testReminderAfterThirtyDaysSnoozeAndBackup() {
        let t0: Int64 = 1_000 * day
        var facts = BackupFacts()
        XCTAssertFalse(facts.remind(at: t0), "nothing to back up")
        facts.firstDataAt = t0
        XCTAssertFalse(facts.remind(at: t0 + 30 * day - 1))
        XCTAssertTrue(facts.remind(at: t0 + 30 * day))
        facts.snoozedUntil = t0 + 30 * day + BackupFacts.snooze
        XCTAssertFalse(facts.remind(at: t0 + 37 * day - 1))
        XCTAssertTrue(facts.remind(at: t0 + 37 * day))
        facts.exportedAt = t0 + 37 * day
        XCTAssertFalse(facts.remind(at: t0 + 67 * day - 1))
        XCTAssertTrue(facts.remind(at: t0 + 67 * day))
        // A sync counts only while its account is shown.
        facts.syncedAt = t0 + 60 * day
        XCTAssertTrue(facts.remind(at: t0 + 67 * day))
        facts.signedIn = true
        XCTAssertFalse(facts.remind(at: t0 + 67 * day))
    }

    func testFactsCountTheOldestLiveRecordAndSkipOnesDuringAWorkout() async throws {
        let url = try storeURL(), store = try WorkoutStore(url: url)
        let empty = try await facts(store)
        XCTAssertEqual(empty, BackupFacts())
        let (gone, kept) = (program("gone", at: 5, deleted: true), program("kept", at: 50))
        try await store.command(in: .local) { tx in
            try tx.put(.programs, payload: gone)
            try tx.put(.programs, payload: kept)
            try tx.put(.timers, payload: #"{"id":"t","name":"T","createdAt":20.5,"updatedAt":21}"#)
        }
        try await store.noteBackup(at: 70)
        try await store.snoozeBackupReminder(until: 80)
        let reopened = try WorkoutStore(url: url)
        let saved = try await facts(reopened)
        XCTAssertEqual(saved, BackupFacts(firstDataAt: 20, exportedAt: 70, snoozedUntil: 80))
        let shown = try await reopened.command(in: .local) { try $0.trainingSnapshot().backup }
        XCTAssertEqual(shown, saved)
    }

    /// Saving a time never makes an open review or edit stale.
    func testTimesLeaveTheShownSpaceAlone() async throws {
        let store = try WorkoutStore(url: storeURL())
        let before = try await store.withWriter { try $0.integer("SELECT version FROM shown_space") }
        try await store.noteBackup(at: 1)
        try await store.snoozeBackupReminder(until: 2)
        let after = try await store.withWriter { try $0.integer("SELECT version FROM shown_space") }
        XCTAssertEqual(before, after)
    }

    func testSyncBelongsToItsAccount() async throws {
        let store = try WorkoutStore(url: storeURL())
        try await store.noteBackup(at: 10)
        // A late reply after signing out.
        try await store.noteSync(at: 20, owner: .account("a"))
        let local = try await facts(store)
        XCTAssertEqual(local, BackupFacts(exportedAt: 10))
        try await store.switchShownSpace(owner: .account("a"), id: "space-a")
        try await store.noteSync(at: 30, owner: .account("a"))
        try await store.switchShownSpace(owner: .account("a"), id: "space-other")
        let other = try await facts(store)
        XCTAssertEqual(other, BackupFacts(exportedAt: 10, syncedAt: 30, signedIn: true))
        try await store.switchShownSpace(owner: .account("b"), id: "space-b")
        let second = try await facts(store)
        XCTAssertEqual(second, BackupFacts(exportedAt: 10, signedIn: true))
    }
}
