#if os(macOS)
import Foundation
import XCTest
@testable import WorkoutDomain
@testable import WorkoutStore

extension PhoneBackupTests {
    /// Optional large fixtures from scripts/ios-library/cutover.test.ts.
    /// The reverse web replay checks every row after the final export.
    func rehearseCutover(_ directory: URL) async throws {
        let at: Int64 = 1_767_355_200_000 // 2026-01-02 12:00 UTC
        for (name, sets) in [("eight-weeks", 360), ("one-year", 2340), ("offline-100", 0)] {
            let bytes = try Data(contentsOf: directory.appending(path: name + ".json"))
            let url = try temporaryURL()
            let writer = try WorkoutStore(url: url)
            let stamp = TrainingWrite(at: at, ids: Counter(offset: 100))
            for pass in 1...2 {
                let preview = try await writer.previewPhoneRestore(bytes, in: .local, includeAccount: true, now: at)
                XCTAssertNil(BackupRules.describeSkipped(preview.skipped))
                let count = try await writer.confirmPhoneRestore(preview, stamp)
                if pass == 1 { XCTAssertGreaterThan(count, sets) }
                else { XCTAssertEqual(count, 0) }
            }
            let reopened = try WorkoutStore(url: url)
            let restored = try await reopened.exportPhoneBackup(in: .local, at: at)
            XCTAssertEqual(try JSON(json: restored), try JSON(json: bytes), name)
            try await reopened.command(in: .local) { tx in
                XCTAssertEqual(try tx.pendingKeys(.setLogs).count, sets)
            }
            var data = restored
            if name == "offline-100" {
                try await logOfflineSession(url, at: at)
                let finished = try WorkoutStore(url: url)
                try await finished.command(in: .local) { tx in
                    XCTAssertNil(try tx.session())
                    XCTAssertEqual(try tx.pendingKeys(.setLogs).count, 100)
                    XCTAssertEqual(try tx.pendingKeys(.workouts).count, 1)
                }
                data = try await finished.exportPhoneBackup(in: .local, at: at + 1_020_000)
            }
            try data.write(to: directory.appending(path: "swift-" + name + ".json"), options: .withoutOverwriting)
        }
    }

    private func logOfflineSession(_ url: URL, at: Int64) async throws {
        let ids = Counter(offset: 10_000)
        var store = try WorkoutStore(url: url)
        try await store.command(in: .local) { tx in
            try tx.startWorkout(program: "rehearsal-offline-100", day: "rehearsal-offline-100-d0",
                                week: 1, TrainingWrite(at: at, ids: ids))
        }
        for index in 0..<100 {
            if index == 50 { store = try WorkoutStore(url: url) }
            let key = RecordKey("rehearsal-offline-100-d0-e\(index / 10):w1:s\(index % 10 + 1)")
            let stamp = TrainingWrite(at: at + Int64(index + 1) * 10_000, ids: ids)
            try await store.command(in: .local) { tx in
                try tx.logSet(plan: key, weight: 20, reps: 10, stamp)
            }
        }
        try await store.command(in: .local) { tx in
            let workout = try tx.finishWorkout(TrainingWrite(at: at + 1_010_000, ids: ids))
            XCTAssertNotNil(workout)
        }
    }
}
#endif
