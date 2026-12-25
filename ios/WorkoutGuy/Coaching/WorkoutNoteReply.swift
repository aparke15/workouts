import SwiftUI
import WorkoutDomain
import WorkoutSync

/// The coaching side of the active exercise's workout note (web
/// WorkoutNote). The trainer replies in a client's space, and the client
/// reads the reply in their trainer's space. In a personal or local space
/// it renders nothing, so the workout is unchanged.
///
/// Training and coaching read the same account scope, so the thread always
/// belongs to the workout on screen.
struct WorkoutNoteReply: View {
    let exercise: RecordKey
    let name: String
    let week: Int
    @Environment(AccountModel.self) private var account
    @Environment(CoachingModel.self) private var coaching
    @Environment(TrainingModel.self) private var training

    /// A new exercise, week, space or saved note loads the thread again.
    private struct Thread: Hashable {
        let exercise: RecordKey
        let week: Int
        let space: String
        let note: String?
    }

    var body: some View {
        if coaching.available, let space = account.snapshot.context?.shownSpace?.coaching,
           CoachingPolicy.showsNoteThread(in: space) {
            NoteReplyView(exercise: exercise, exerciseName: name, week: week, showsNote: false, space: space,
                          syncedAt: account.snapshot.lastSyncedAt)
                .id(Thread(exercise: exercise, week: week, space: space.id,
                           note: training.snapshot?.workoutNotes[exercise]))
                .listRowBackground(Color.clear)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("workout.noteThread")
        }
    }
}
