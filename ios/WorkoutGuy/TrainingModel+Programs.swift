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

        var isCopy: Bool {
            if case .copy = self { return true }
            if case .next = self { return true }
            return false
        }
    }
}
