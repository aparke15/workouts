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

    /// Off for signed-in accounts until #109 and #111 are fixed (SignedInRestore).
    var canRestoreBackups: Bool { store?.isLocal == true || SignedInRestore.isEnabled }

    func restore(_ preview: PhoneRestorePreview, resolution: GoalResolution?) async throws -> Int {
        let (store, space) = try backupDestination()
        guard preview.destination == space else { throw StoreError.wrongSpace }
        saving = true
        defer { if self.store === store { saving = false } }
        #if DEBUG
        try await debug.beforeRestore(store, in: space, resolution: resolution)
        #endif
        let stamp = TrainingWrite(at: backupNow, ids: RandomIDs())
        let result = try await store.command(in: space) { try $0.confirmRestore(preview, stamp, resolution: resolution) }
        guard self.store === store else { throw StoreError.wrongSpace }
        snapshot = result.snapshot
        historyRevision += 1
        alerts.update(nil, pausedAt: nil)
        committed(to: store)
        return result.merged
    }

    func importProgram(_ preview: ProgramFilePreview) async throws -> ProgramImportResult {
        let (store, space) = try backupDestination()
        guard preview.destination == space else { throw StoreError.wrongSpace }
        saving = true
        defer { if self.store === store { saving = false } }
        #if DEBUG
        try await debug.beforeImport(store, in: space)
        #endif
        let stamp = TrainingWrite(at: Self.now, ids: RandomIDs())
        let result = try await store.command(in: space) { try $0.confirmProgramImport(preview, stamp) }
        guard self.store === store else { throw StoreError.wrongSpace }
        snapshot = result.snapshot
        historyRevision += 1
        committed(to: store)
        return result
    }
}
