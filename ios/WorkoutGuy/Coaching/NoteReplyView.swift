import SwiftUI
import WorkoutDomain

/// One exercise's note for one week, with the trainer's reply (web
/// ExerciseNote). Clients read the reply; trainers in a client's space
/// write it. Present it from the workout's exercise notes once #120 wires
/// the shell (ios/docs/trainer-client.md).
struct NoteReplyView: View {
    let exercise: RecordKey
    let exerciseName: String
    let week: Int
    @Environment(CoachingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    @State private var thread: NoteThread?
    @State private var draft = ""
    @State private var saving = false

    private var replies: Bool {
        model.state?.shown.map(CoachingPolicy.repliesInstead(in:)) ?? false
    }

    var body: some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(exerciseName) · week \(week)").font(.headline).accessibilityAddTraits(.isHeader)
                if let note = thread?.noteText {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(replies ? "their note" : "your note").font(.footnote.bold()).foregroundStyle(theme.dim)
                        Text(note).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("note.text")
                } else {
                    Text("No note this week.").foregroundStyle(theme.dim)
                }
                if replies {
                    TextField("Reply", text: $draft, axis: .vertical)
                        .lineLimit(2...6)
                        .padding(10)
                        .background(theme.raised, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityIdentifier("note.reply.field")
                    HStack {
                        Text("\(draft.utf16.count) / \(Limits.exerciseNote)").font(.footnote)
                            .foregroundStyle(draft.utf16.count > Limits.exerciseNote ? theme.bad : theme.dim)
                        Spacer()
                        Button("Send reply") { send() }
                            .buttonStyle(WorkoutButtonStyle(variant: .primary, expand: false))
                            .disabled(saving || draft == (thread?.replyText ?? "") || draft.utf16.count > Limits.exerciseNote)
                            .accessibilityIdentifier("note.reply.send")
                    }
                    if thread?.waiting == true {
                        Text("waiting for your reply").font(.footnote).foregroundStyle(theme.missText)
                    }
                } else if let reply = thread?.replyText, !reply.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("trainer’s reply").font(.footnote.bold()).foregroundStyle(theme.dim)
                        Text(reply).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("note.reply.text")
                }
            }
        }
        .task(id: model.state?.epoch) { await load() }
    }

    private func load() async {
        thread = await model.thread(exercise: exercise, week: week)
        draft = thread?.replyText ?? ""
    }

    private func send() {
        saving = true
        Task {
            if await model.reply(draft, exercise: exercise, week: week) { await load() }
            saving = false
        }
    }
}
