import SwiftUI
import WorkoutDomain

/// One exercise's note for one week, with the trainer's reply (web
/// ExerciseNote). Clients read the reply; trainers in a client's space
/// write it. The workout shows it through WorkoutNoteReply with
/// `showsNote: false`, because the set entry already shows the note.
struct NoteReplyView: View {
    let exercise: RecordKey
    let exerciseName: String
    let week: Int
    var showsNote = true
    /// The workout's space. Nil uses the coaching screen's.
    var space: CoachingSpace?
    /// When this phone last synced, so a reply that arrived shows.
    var syncedAt: Int64?
    @Environment(CoachingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    @State private var thread: NoteThread?
    @State private var draft = ""
    @State private var saving = false

    private var replies: Bool {
        (space ?? model.state?.shown).map(CoachingPolicy.repliesInstead(in:)) ?? false
    }

    private struct Version: Equatable {
        let epoch: Int?
        let syncedAt: Int64?
    }

    var body: some View {
        WorkoutCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(exerciseName) · week \(week)").font(.headline).accessibilityAddTraits(.isHeader)
                if showsNote {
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
                } else if let thread, !thread.visible {
                    // As on web, nothing to reply to until the client writes.
                    Text(replies ? "No note from your client this week." : "Add a workout note and your trainer can reply.")
                        .foregroundStyle(theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("note.empty")
                }
                if replies && (showsNote || thread?.visible == true) {
                    TextField("Reply", text: $draft, axis: .vertical)
                        .lineLimit(2...6)
                        .padding(10)
                        .background(theme.raised, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityIdentifier("note.reply.field")
                        .editsOnTap(reach: 0)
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
                } else if !replies, !showsNote, thread?.note != nil {
                    Text("No reply yet.").foregroundStyle(theme.dim)
                        .accessibilityIdentifier("note.reply.none")
                }
                if replies ? thread?.noteText != nil : thread?.replyText.isEmpty == false {
                    ReportProblemLink()
                }
            }
        }
        .task(id: Version(epoch: model.state?.epoch, syncedAt: syncedAt)) { await load() }
    }

    private func load() async {
        let latest = await model.thread(exercise: exercise, week: week)
        guard !Task.isCancelled else { return }
        // A sync must not replace a reply being typed.
        if draft == (thread?.replyText ?? "") { draft = latest?.replyText ?? "" }
        thread = latest
    }

    private func send() {
        saving = true
        Task {
            let sent = draft
            if await model.reply(sent, exercise: exercise, week: week) {
                await load()
                // The stored reply is trimmed.
                if draft == sent { draft = thread?.replyText ?? "" }
            }
            saving = false
        }
    }
}
