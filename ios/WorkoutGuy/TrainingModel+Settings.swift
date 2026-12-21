import Foundation
import SQLite3
import WorkoutDomain
import WorkoutStore

extension TrainingModel {
    func accountPreferences() async throws -> AccountPreferences {
        guard let store, let space else { throw StoreError.wrongSpace }
        return try await store.command(in: space) { tx in try tx.accountPreferences() }
    }

    /// Saves one account setting in its own transaction and refreshes the
    /// snapshot, so plates, templates and new exercises see the new unit.
    func changePreference(_ change: PreferenceChange,
                          reviewing review: AccountPreferences) async throws -> AccountPreferences {
        guard let store, let space, !saving else { throw StoreError.wrongSpace }
        saving = true
        defer { saving = false }
        let stamp = TrainingWrite(at: Self.now, ids: RandomIDs())
        let draft = snapshot?.draft?.program.id
        #if DEBUG
        let fail = PreferenceDebug.takeFailure()
        if PreferenceDebug.takeCompetingChange() {
            try await store.command(in: space) { tx in
                let row: RecordValue = [
                    "id": "settings", "unit": "kg", "mark": ["kind": "color", "color": "blue"],
                    "createdAt": 1, "updatedAt": .integer(stamp.at),
                ]
                try tx.put(.accountSettings, payload: String(decoding: row.jsonData(), as: UTF8.self))
            }
        }
        #endif
        let (preferences, next) = try await store.command(in: space) { tx in
            try tx.changePreference(change, reviewing: review, stamp)
            #if DEBUG
            if fail {
                throw StoreError.sqlite(code: SQLITE_FULL, extendedCode: SQLITE_FULL, message: "test")
            }
            #endif
            return (try tx.accountPreferences(), try tx.trainingSnapshot(draft: draft))
        }
        snapshot = next
        historyRevision += 1
        return preferences
    }
}

#if DEBUG
/// -failFirstPreference: the first save fails inside its transaction.
/// -stalePreference: another change lands just before the first save.
@MainActor
enum PreferenceDebug {
    private static var failed = false
    private static var competed = false

    static func takeFailure() -> Bool {
        guard ProcessInfo.processInfo.arguments.contains("-failFirstPreference"), !failed else { return false }
        failed = true
        return true
    }

    static func takeCompetingChange() -> Bool {
        guard ProcessInfo.processInfo.arguments.contains("-stalePreference"), !competed else { return false }
        competed = true
        return true
    }
}
#endif
