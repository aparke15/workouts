import Foundation
import WorkoutDomain
import WorkoutStore

extension TrainingModel {
    func readProgramReview<Value: Sendable>(
        _ read: @Sendable (borrowing StoreCommand) throws -> Value
    ) async throws -> Value {
        guard let store, let space, !saving else { throw StoreError.wrongSpace }
        return try await store.command(in: space, read)
    }

    func refreshPrograms() async {
        guard !saving else { return }
        editor = nil
        snapshot = nil
        await open()
    }

    enum DraftRoute: Sendable {
        case begin(String, DraftSource, ProgramLineup)
        case resume(RecordKey, ProgramLineup)
        case next(NextProgramReview, name: String, edits: [RecordKey: StartWeightEdit])
        case copy(RecordKey, name: ProgramCopyName, asTemplate: Bool, reviewing: ProgramLineup)
        case leave
        case recovery(ProgramRecoveryAction, title: String, reviewing: ProgramLineup)

        var isRecovery: Bool {
            if case .recovery = self { return true }
            return false
        }

        var makesProgram: Bool {
            switch self {
            case .begin, .next, .copy: true
            case .resume, .leave, .recovery: false
            }
        }

        var isCopy: Bool {
            if case .copy = self { return true }
            if case .next = self { return true }
            return false
        }
    }
}

extension TrainingModel {
    /// The snapshot and Undo receipt must come from the same transaction.
    /// Retry keeps the reviewed lineup, even if the notice has since expired.
    func changeWorkoutSkip(_ action: WorkoutSkipAction, reviewing review: ProgramLineup) {
        guard let store, let space, !saving, snapshot?.session == nil,
              snapshot?.draft == nil, timerLibrary == nil else { return }
        saving = true
        retry = nil
        let stamp = TrainingWrite(at: Self.now, ids: RandomIDs())
        Task {
            // The next scope owns the flag once this one has been left.
            var left = false
            defer { if !left { saving = false } }
            do {
                let updated = try await store.command(in: space) { tx in
                    try tx.changeWorkoutSkip(action, reviewing: review, stamp)
                }
                #if DEBUG
                await debug.afterReply(.skip)
                #endif
                committed(to: store)
                guard self.store === store else { left = true; return }
                snapshot = updated
                createdInactive = nil
                historyRevision += 1
            } catch _ where self.store !== store {
                // The space changed while this was saving. The screen is already another scope's.
                left = true
            } catch let problem as PhoneBackupError {
                draftProblem = "Nothing changed. " + BackupFiles.message(problem)
            } catch StoreError.sqlite, is CocoaError {
                retry = { [weak self] in self?.changeWorkoutSkip(action, reviewing: review) }
                showFailure = true
            } catch {
                snapshot = nil
                await open()
                lineupChanged = snapshot != nil
            }
        }
    }
}
