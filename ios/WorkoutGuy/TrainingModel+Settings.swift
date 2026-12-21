import Foundation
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
        let fault = try await debug.preferenceFault(store, in: space, at: stamp.at)
        #endif
        let (preferences, next) = try await store.command(in: space) { tx in
            try tx.changePreference(change, reviewing: review, stamp)
            #if DEBUG
            try fault.check()
            #endif
            return (try tx.accountPreferences(), try tx.trainingSnapshot(draft: draft))
        }
        snapshot = next
        historyRevision += 1
        return preferences
    }
}
