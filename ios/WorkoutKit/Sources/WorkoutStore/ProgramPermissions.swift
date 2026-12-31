import WorkoutDomain

/// Clients train from their trainer's programs. They log, skip, add sets and
/// exercises to a workout, change goals, choose the current program and
/// repeat a cycle. Structure is the trainer's (web `useCanEdit`, `push_records`).
public enum ProgramPermissionError: Error, Equatable {
    case trainerOnly
    /// Workout notes in a client's space are the client's. A trainer replies.
    case clientWritesNotes
}

extension StoreCommand {
    /// The phone's own programs or an account's space. An account with no
    /// space yet holds no programs.
    func checkTrainingSpace() throws {
        guard (space.owner == .anonymous) == (space.id == ShownSpace.local.id) else { throw StoreError.wrongSpace }
    }

    /// One-off workouts belong to whoever trains in the space.
    func checkMayEdit(_ program: RecordKey? = nil) throws {
        guard !client || program == SlotID.oneOffs else { throw ProgramPermissionError.trainerOnly }
    }

    /// `push_records` refuses any version of a trainer's workout note in a
    /// client's space, its deletion too, so one could never leave this phone.
    func checkMayWriteNotes() throws {
        guard !trainsClient else { throw ProgramPermissionError.clientWritesNotes }
    }
}
