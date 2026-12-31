import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

extension WorkoutStoreTests {
    func testAccountPreferencesDefaultRollBackKeepFieldsAndRefuseStaleReviews() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let initial = try await store.command(in: .local) { try $0.accountPreferences() }
        XCTAssertNil(initial.explicitUnit)
        XCTAssertEqual(initial.unit, "lb")
        XCTAssertNil(initial.storedMark)
        XCTAssertEqual(initial.mark, .color("accent"))
        XCTAssertEqual(initial.countdown, 5)
        XCTAssertFalse(initial.combinedWorkoutView)

        do {
            try await store.command(in: .local) { tx in
                try tx.changePreference(.unit("kg"), reviewing: initial, stamp("a", 10))
                throw Interrupted.offline
            }
            XCTFail()
        } catch Interrupted.offline {}
        try await store.command(in: .local) { tx in XCTAssertNil(try tx.settingsRow()) }

        try await store.command(in: .local) { tx in
            try tx.write(.accountSettings, ["id": "settings", "countdown": 10, "workoutView": "combined",
                                            "future": ["x": true], "createdAt": 5, "updatedAt": 6])
        }
        let review = try await store.command(in: .local) { try $0.accountPreferences() }
        XCTAssertEqual(review.countdown, 10)
        XCTAssertTrue(review.combinedWorkoutView)
        XCTAssertNil(review.explicitUnit)
        try await store.command(in: .local) { tx in
            try tx.changePreference(.unit("kg"), reviewing: review, stamp("b", 20))
            // The same setting changed since the review; another one did not.
            XCTAssertThrowsError(try tx.changePreference(.unit("lb"), reviewing: review, stamp("c", 30))) {
                XCTAssertEqual($0 as? PreferenceError, .stale)
            }
            try tx.changePreference(.mark(.emoji("🔥")), reviewing: review, stamp("d", 40))
            let current = try tx.accountPreferences()
            for invalid in [PreferenceChange.unit("st"), .mark(.emoji("ok")), .mark(.color("beige")), .mark(.emoji(""))] {
                XCTAssertThrowsError(try tx.changePreference(invalid, reviewing: current, stamp())) {
                    XCTAssertEqual($0 as? PreferenceError, .invalid)
                }
            }
            let row = try payload(tx, .accountSettings, "settings")
            XCTAssertEqual(row["unit"], "kg")
            XCTAssertEqual(row["mark"], ["kind": "emoji", "emoji": "🔥"])
            XCTAssertEqual(row["createdAt"], 5)
            XCTAssertEqual(row["updatedAt"], 40)
            XCTAssertEqual(row["countdown"], 10)
            XCTAssertEqual(row["workoutView"], "combined")
            XCTAssertEqual(row["future"]["x"], true)
            // Saving the value already stored writes nothing.
            let pending = try tx.record(.accountSettings, id: "settings")?.pending
            try tx.changePreference(.unit("kg"), reviewing: current, stamp("e", 50))
            XCTAssertEqual(try tx.record(.accountSettings, id: "settings")?.pending, pending)
            XCTAssertEqual(try payload(tx, .accountSettings, "settings")["updatedAt"], 40)
        }

        let reopened = try WorkoutStore(url: url)
        try await reopened.command(in: .local) { tx in
            let preferences = try tx.accountPreferences()
            XCTAssertEqual(preferences.explicitUnit, "kg")
            XCTAssertEqual(preferences.storedMark, .emoji("🔥"))
            let equipment = try tx.trainingSnapshot().equipment
            XCTAssertEqual(equipment.unit, "kg")
            XCTAssertEqual(equipment.explicitUnit, "kg")
            // A review from another connection is never applied.
            XCTAssertThrowsError(try tx.changePreference(.unit("lb"), reviewing: review, stamp())) {
                XCTAssertEqual($0 as? StoreError, .wrongSpace)
            }
        }
        let other = try await reopened.switchShownSpace(owner: .account("lee"), id: "second")
        try await reopened.command(in: other) { tx in
            let preferences = try tx.accountPreferences()
            XCTAssertNil(preferences.explicitUnit)
            XCTAssertNil(preferences.storedMark)
            XCTAssertNil(try tx.trainingSnapshot().equipment.explicitUnit)
        }
    }

    func testCountdownAndWorkoutViewShareTheTimersAndWorkoutTabFields() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        let initial = try await store.command(in: .local) { try $0.accountPreferences() }
        XCTAssertEqual(IntervalTimer.countdownOptions, [0, 3, 5, 10])
        XCTAssertEqual(initial.countdown, 5)
        XCTAssertEqual(initial.workoutView, .programs)
        try await store.command(in: .local) { tx in
            try tx.write(.accountSettings, ["id": "settings", "unit": "kg", "future": 1, "createdAt": 1, "updatedAt": 2])
        }
        let review = try await store.command(in: .local) { try $0.accountPreferences() }
        try await store.command(in: .local) { tx in
            try tx.changePreference(.countdown(10), reviewing: review, stamp("a", 10))
            try tx.changePreference(.workoutView(.combined), reviewing: review, stamp("b", 20))
            for invalid in [7, -1, 60] {
                XCTAssertThrowsError(try tx.changePreference(.countdown(invalid), reviewing: review, stamp())) {
                    XCTAssertEqual($0 as? PreferenceError, .invalid, "\(invalid)")
                }
            }
            let row = try payload(tx, .accountSettings, "settings")
            XCTAssertEqual(row["countdown"], 10)
            XCTAssertEqual(row["workoutView"], "combined")
            XCTAssertEqual(row["unit"], "kg")
            XCTAssertEqual(row["future"], 1)
            XCTAssertEqual(row["createdAt"], 1)
            XCTAssertEqual(row["updatedAt"], 20)
            // Timers, timed sets and the Workout tab read the same fields.
            XCTAssertEqual(try tx.timerLibrary().countdown, 10)
            XCTAssertEqual(try tx.programLineup().view, .combined)
            let current = try tx.accountPreferences()
            XCTAssertEqual(current.countdown, 10)
            XCTAssertEqual(current.workoutView, .combined)
            // Off is stored as 0, not as a missing value that means five seconds.
            try tx.changePreference(.countdown(0), reviewing: current, stamp("c", 30))
            XCTAssertEqual(try payload(tx, .accountSettings, "settings")["countdown"], 0)
            XCTAssertEqual(try tx.accountPreferences().countdown, 0)
            XCTAssertEqual(try tx.timerLibrary().countdown, 0)
        }

        // A failed write must leave both fields intact. Retry must still compare
        // the original review if the other screens save new choices in between.
        let shown = try await store.command(in: .local) { try $0.accountPreferences() }
        do {
            try await store.command(in: .local) { tx in
                try tx.changePreference(.countdown(5), reviewing: shown, stamp("retry", 35))
                try tx.changePreference(.workoutView(.programs), reviewing: shown, stamp("retry", 36))
                throw Interrupted.offline
            }
            XCTFail("Expected rollback")
        } catch Interrupted.offline {}
        try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.accountPreferences(), shown)
            try tx.changeTimer(.countdown(3), reviewing: tx.timerLibrary(), stamp("d", 40))
        }
        try await store.command(in: .local) { tx in
            try tx.setWorkoutListView(.programs, reviewing: tx.programLineup(), stamp("e", 50))
        }
        try await store.command(in: .local) { tx in
            XCTAssertThrowsError(try tx.changePreference(.countdown(5), reviewing: shown, stamp())) {
                XCTAssertEqual($0 as? PreferenceError, .stale)
            }
            XCTAssertThrowsError(try tx.changePreference(.workoutView(.combined), reviewing: shown, stamp())) {
                XCTAssertEqual($0 as? PreferenceError, .stale)
            }
            // A setting the other screens left alone still saves and keeps their changes.
            try tx.changePreference(.unit("lb"), reviewing: shown, stamp("f", 60))
            let fresh = try tx.accountPreferences()
            XCTAssertEqual(fresh.countdown, 3)
            XCTAssertEqual(fresh.workoutView, .programs)
            XCTAssertEqual(fresh.explicitUnit, "lb")
        }
    }

    func testDeletedAccountSettingsStartFreshAfterReview() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            try tx.write(.accountSettings, ["id": "settings", "unit": "kg", "mark": ["kind": "color", "color": "teal"],
                                            "future": 1, "createdAt": 1, "updatedAt": 2])
            let before = try tx.accountPreferences()
            XCTAssertEqual(before.storedMark, .color("teal"))
            let old = try XCTUnwrap(tx.settingsRow())
            try tx.revise(.accountSettings, old, stamp("delete", 3)) { $0["deletedAt"] = 3 }
            XCTAssertThrowsError(try tx.changePreference(.mark(.color("red")), reviewing: before, stamp("x", 4))) {
                XCTAssertEqual($0 as? PreferenceError, .stale)
            }
            let fresh = try tx.accountPreferences()
            XCTAssertNil(fresh.explicitUnit)
            XCTAssertNil(fresh.storedMark)
            XCTAssertNil(try tx.trainingSnapshot().equipment.explicitUnit)
            try tx.changePreference(.mark(.color("red")), reviewing: fresh, stamp("y", 5))
            let row = try payload(tx, .accountSettings, "settings")
            XCTAssertEqual(row["mark"], ["kind": "color", "color": "red"])
            XCTAssertFalse(row.has("deletedAt"))
            XCTAssertFalse(row.has("future"))
            XCTAssertFalse(row.has("unit"))
            XCTAssertEqual(row["createdAt"], 1)
        }
    }

    func testSetsExportReadsOnlyTheShownSpaceAndSkipsEmptyHistories() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        try await store.command(in: .local) { [calendar] tx in
            XCTAssertNil(try tx.exportSets(calendar: calendar))
            try tx.write(.programs, ["id": "p", "name": "Plan", "weeks": 1, "isTemplate": false, "updatedAt": 1])
            try tx.write(.setLogs, ["id": "l", "programId": "p", "exerciseId": "e", "setPlanId": "e:w1:s1", "week": 1,
                                    "date": 0, "done": false, "updatedAt": 1])
            // The web shows the button once a set is logged, even if its exercise is missing.
            let csv = try XCTUnwrap(try tx.exportSets(calendar: calendar))
            XCTAssertEqual(csv, SetsCSV.header.joined(separator: ",") + "\r\n")
        }
        // Signed in, only the shown space's sets. Another space's never show up.
        let shared = try await store.switchShownSpace(owner: .account("sam"), id: "personal")
        try await store.command(in: shared) { [calendar] tx in XCTAssertNil(try tx.exportSets(calendar: calendar)) }
        let empty = try await store.switchShownSpace(owner: .account("sam"), id: ShownSpace.local.id)
        try await store.command(in: empty) { [calendar] tx in
            XCTAssertThrowsError(try tx.exportSets(calendar: calendar)) {
                XCTAssertEqual($0 as? PhoneBackupError, .unsupportedDestination)
            }
        }
    }
}
