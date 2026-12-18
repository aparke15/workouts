import Foundation
import WorkoutDomain
import WorkoutStore

extension TrainingModel {
    var backupNow: Int64 {
        #if DEBUG
        if debug.backupClockRewound { return 0 }
        #endif
        return Self.now
    }

    func restore(_ preview: PhoneRestorePreview, resolution: GoalResolution?) async throws -> Int {
        let (store, space) = try backupDestination()
        guard preview.destination == space else { throw StoreError.wrongSpace }
        saving = true
        defer { saving = false }
        #if DEBUG
        try await debug.beforeRestore(store, in: space, resolution: resolution)
        #endif
        let result = try await store.confirmPhoneRestoreWithSnapshot(
            preview, TrainingWrite(at: backupNow, ids: RandomIDs()), resolution: resolution)
        snapshot = result.snapshot
        historyRevision += 1
        alerts.update(nil, pausedAt: nil)
        return result.merged
    }

    func importProgram(_ preview: ProgramFilePreview) async throws -> ProgramImportResult {
        let (store, space) = try backupDestination()
        guard preview.destination == space else { throw StoreError.wrongSpace }
        saving = true
        defer { saving = false }
        #if DEBUG
        try await debug.beforeImport(store, in: space)
        #endif
        let result = try await store.confirmProgramImport(preview, TrainingWrite(at: Self.now, ids: RandomIDs()))
        snapshot = result.snapshot
        historyRevision += 1
        return result
    }
}
