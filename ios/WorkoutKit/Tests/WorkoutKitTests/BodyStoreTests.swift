import Foundation
import WorkoutDomain
import XCTest
@testable import WorkoutStore

private let days = BodyDay(zone: TimeZone(identifier: "America/New_York")!)
private let time: Int64 = 1_800_000_000_000
private let today = "2027-01-15"
private let saveBody = BodyAction.save(day: today, weight: 75, bodyFat: 19, unit: "kg")

extension WorkoutStoreTests {
    func testBodyAcknowledgementPreservesOnlyTheExactDeletionForUndo() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let id: RecordKey = "w-2027-01-15"
        _ = try await store.command(in: .local) { tx in
            try tx.changeBody(saveBody, reviewing: tx.bodyJournal(), days: days, stamp("", time))
        }
        let receipt = try await store.command(in: .local) { tx in
            try tx.changeBody(.delete(id), reviewing: tx.bodyJournal(), days: days, stamp("", time + 1))
        }
        let other = try WorkoutStore(url: url)
        try await other.command(in: .local) { tx in
            XCTAssertNil(try tx.bodyJournal(carryingUndoFrom: receipt).deletedDay)
        }
        let refreshed = try await store.command(in: .local) { tx in
            try tx.bodyJournal(carryingUndoFrom: receipt)
        }
        XCTAssertEqual(refreshed.deletedDay, today)
        _ = try await store.command(in: .local) { tx in
            try tx.changeBody(.undo, reviewing: refreshed, days: days, stamp("", time + 2))
        }
        _ = try await other.command(in: .local) { tx in
            try tx.changeBody(.delete(id), reviewing: tx.bodyJournal(), days: days, stamp("", time + 3))
        }
        try await store.command(in: .local) { tx in
            let current = try tx.bodyJournal(carryingUndoFrom: receipt)
            XCTAssertNil(current.deletedDay)
            XCTAssertThrowsError(try tx.changeBody(.undo, reviewing: current, days: days, stamp("", time + 4)))
        }
    }

    func testBodyRollbackReopenReplacementAndUndo() async throws {
        let url = try temporaryStoreURL()
        let store = try WorkoutStore(url: url)
        let original = try await store.command(in: .local) { tx in
            try tx.changeBody(saveBody, reviewing: tx.bodyJournal(), days: days, stamp("", time + 600000))
        }
        let id = try XCTUnwrap(original.entries.first?.id)
        XCTAssertEqual(id, "w-2027-01-15")
        let pending = try await store.command(in: .local) { tx in
            try XCTUnwrap(tx.record(.bodyEntries, key: id)?.pending)
        }
        do {
            try await store.command(in: .local) { tx in
                try tx.changeBody(.delete(id), reviewing: original, days: days, stamp("", time))
                throw Interrupted.offline
            }
            XCTFail("Committed interrupted delete")
        } catch Interrupted.offline {}
        let receipt = try await store.command(in: .local) { tx in
            XCTAssertEqual(try tx.bodyJournal().entries, original.entries)
            XCTAssertEqual(try tx.record(.bodyEntries, key: id)?.pending, pending)
            return try tx.changeBody(.delete(id), reviewing: original, days: days, stamp("", time))
        }
        XCTAssertTrue(receipt.entries.isEmpty)
        let restored = try await store.command(in: .local) { tx in
            XCTAssertTrue(try tx.record(.bodyEntries, key: id)?.deletedAt != nil)
            return try tx.changeBody(.undo, reviewing: receipt, days: days, stamp("", time))
        }
        XCTAssertEqual(restored.entry(on: today)?["weight"].number, 75)
        let revised = try await store.command(in: .local) { tx in
            try tx.changeBody(.save(day: today, weight: nil, bodyFat: 18, unit: "kg"),
                              reviewing: restored, days: days, stamp("", time))
        }
        let peer = try WorkoutStore(url: url)
        try await peer.command(in: .local) { tx in
            let journal = try tx.bodyJournal()
            XCTAssertEqual(journal.entries.count, 1)
            let row = try XCTUnwrap(journal.entry(on: today))
            XCTAssertNil(row["weight"].number)
            XCTAssertEqual(row["bodyFat"].number, 18)
            XCTAssertEqual(row["createdAt"].number, Double(time + 600000))
            XCTAssertGreaterThan(try XCTUnwrap(row["updatedAt"].number), Double(time + 600000))
            XCTAssertGreaterThan(try XCTUnwrap(tx.record(.bodyEntries, key: id)?.pending), pending)
            XCTAssertThrowsError(try tx.changeBody(.delete(id), reviewing: revised, days: days, stamp("", time)))
            _ = try tx.changeBody(saveBody, reviewing: journal, days: days, stamp("", time))
        }
        try await store.command(in: .local) { tx in
            for (action, review) in [(BodyAction.undo, receipt), (.delete(id), revised), (saveBody, revised)] {
                XCTAssertThrowsError(try tx.changeBody(action, reviewing: review, days: days, stamp("", time))) {
                    XCTAssertEqual($0 as? BodyError, .stale)
                }
            }
            XCTAssertEqual(try tx.bodyJournal().entry(on: today)?["bodyFat"].number, 19)
        }
    }

    func testBodyLocalLimitsAndIsolation() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL(), initialSpace: home)
        let review = try await store.command(in: home) { tx in
            let journal = try tx.bodyJournal()
            for input: BodyAction in [
                .save(day: "2027-01-16", weight: 75, bodyFat: nil, unit: "kg"),
                .save(day: "2026-04-31", weight: 75, bodyFat: nil, unit: "kg"),
                .save(day: today, weight: nil, bodyFat: nil, unit: "lb"),
                .save(day: today, weight: .nan, bodyFat: 20, unit: "kg"),
                .save(day: today, weight: 1501, bodyFat: nil, unit: "lb"),
                .save(day: today, weight: 0, bodyFat: nil, unit: "kg"),
                .save(day: today, weight: 1, bodyFat: 81, unit: "lb"),
                .save(day: today, weight: 1, bodyFat: 0, unit: "lb"),
                .save(day: today, weight: 10, bodyFat: nil, unit: "stone")
            ] {
                XCTAssertThrowsError(try tx.changeBody(input, reviewing: journal, days: days, stamp("", time))) {
                    XCTAssertEqual($0 as? BodyError, .invalid)
                }
            }
            XCTAssertTrue(try tx.pendingKeys(.bodyEntries).isEmpty)
            return try tx.changeBody(saveBody, reviewing: journal, days: days, stamp("", time))
        }
        let second = try await store.switchShownSpace(owner: home.owner, id: "other")
        try await store.command(in: second) { tx in
            XCTAssertEqual(try tx.bodyJournal().entries, review.entries)
            XCTAssertThrowsError(try tx.changeBody(saveBody, reviewing: review, days: days, stamp("", time)))
        }
        let other = try await store.switchShownSpace(owner: .account("different"), id: second.id)
        try await store.command(in: other) { tx in
            XCTAssertTrue(try tx.bodyJournal().entries.isEmpty)
            XCTAssertTrue(try tx.pendingKeys(.bodyEntries).isEmpty)
            XCTAssertThrowsError(try tx.changeBody(saveBody, reviewing: review, days: days, stamp("", time)))
        }
    }

    func testBodyRequiresAccountChoiceAndOldBackupCannotReverseDelete() async throws {
        let store = try WorkoutStore(url: temporaryStoreURL())
        try await store.command(in: .local) { tx in
            _ = try tx.changeBody(saveBody, reviewing: tx.bodyJournal(), days: days, stamp("", time + 1000))
        }
        let file = try await store.exportPhoneBackup(in: .local, at: time)
        let target = try WorkoutStore(url: temporaryStoreURL())
        for pass in 0...2 {
            let include = pass != 0
            let review = try await target.previewPhoneRestore(file, in: .local, includeAccount: include, now: time)
            _ = try await target.confirmPhoneRestore(review, stamp("", time))
            try await target.command(in: .local) { tx in
                let journal = try tx.bodyJournal()
                if pass != 1 {
                    XCTAssertTrue(journal.entries.isEmpty)
                } else {
                    XCTAssertEqual(journal.entry(on: today)?["weight"].number, 75)
                    _ = try tx.changeBody(.delete("w-2027-01-15"), reviewing: journal, days: days, stamp("", time))
                }
            }
        }
        try await target.command(in: .local) { tx in
            XCTAssertNotNil(try tx.record(.bodyEntries, id: "w-" + today)?.deletedAt)
            XCTAssertEqual(try tx.pendingKeys(.bodyEntries), ["w-2027-01-15"])
        }
    }
}
