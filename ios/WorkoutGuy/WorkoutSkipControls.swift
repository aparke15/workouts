import SwiftUI
import WorkoutDomain
import WorkoutStore

struct WorkoutSkipControls: View {
    @Environment(TrainingModel.self) private var model
    let lineup: ProgramLineup
    let program: TrainingProgram
    let day: RecordValue
    let week: Int
    let state: WorkoutSkipState

    var body: some View {
        let id = program.program.id
        let key = day.id
        let context = "\(day["name"].text ?? "Workout"), \(program.program["name"].text ?? "Program"), week \(week)"
        switch state {
        case .open(let started):
            let title = started ? "Skip the rest" : "Skip workout"
            Button(title) {
                model.changeWorkoutSkip(.skip(program: id, day: key, week: week), reviewing: lineup)
            }
            .accessibilityLabel("\(title), \(context)")
            .accessibilityHint(started ? "Keeps completed sets and skips only open sets" : "Marks open sets skipped without recording a workout")
            .accessibilityIdentifier(started ? "workout.skipRest" : "workout.skip.day")
        case .skipped(true):
            if program.day(key, week: week).supportsPhoneLogging {
                Button("Start skipped workout", systemImage: "play.fill") {
                    model.save { tx, stamp in
                        try tx.startSkippedWorkout(program: id, day: key, week: week, reviewing: lineup, stamp)
                    }
                }
                .accessibilityLabel("Start skipped workout, \(context)")
                .accessibilityHint("Reopens the skipped sets and starts training")
                .accessibilityIdentifier("workout.skip.start")
            }
            Button("Unskip workout") {
                model.changeWorkoutSkip(.unskip(program: id, day: key, week: week), reviewing: lineup)
            }
            .accessibilityLabel("Unskip workout, \(context)")
            .accessibilityIdentifier("workout.unskip")
        case .skipped(false):
            Text("A later week has logs. This workout can’t be reopened.")
                .font(.footnote).foregroundStyle(.themeDim)
        case .unavailable, .done:
            EmptyView()
        }
    }
}

/// Advancing a week must not hide a skip the user can still undo after relaunch.
/// Any earlier skipped weeks are already locked by the previous week's logs.
struct PreviousWorkoutSkips: View {
    let lineup: ProgramLineup
    let program: TrainingProgram

    var body: some View {
        let progress = program.progress
        let previous = progress.currentWeek - 1
        if previous > 0 {
            let days = progress.days.filter {
                if case .skipped = progress.skipState(day: $0.id, week: previous) { return true }
                return false
            }
            if !days.isEmpty {
                ThemedSection("Skipped · \(program.program["name"].text ?? "Program") · Week \(previous)") {
                    ForEach(days, id: \.id) { day in
                        Text(day["name"].text ?? "Workout").font(.headline)
                        WorkoutSkipControls(lineup: lineup, program: program, day: day, week: previous,
                                            state: .skipped(canReopen: progress.canUnskip(week: previous)))
                    }
                }
            }
        }
    }
}

struct WorkoutSkipNotice: View {
    @Environment(TrainingModel.self) private var model
    @State private var expired = false
    let receipt: WorkoutSkipReceipt
    let lineup: ProgramLineup

    var body: some View {
        if !expired {
            let text = receipt.partial ? "Rest of \(receipt.name) skipped." :
                (receipt.skipped ? "\(receipt.name) skipped." : "\(receipt.name) unskipped.")
            HStack {
                Text(text).font(.headline).accessibilityIdentifier("workout.skip.notice")
                Spacer()
                Button {
                    guard !expired, receipt.id == model.snapshot?.workoutSkip?.id else { return }
                    model.changeWorkoutSkip(.undo(receipt), reviewing: lineup)
                } label: {
                    Text("Undo").fontWeight(.semibold).underline().frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .fixedSize()
                .accessibilityHint("Undo the change to \(receipt.name)")
                .accessibilityIdentifier("workout.skip.undo")
            }
            .padding(.horizontal)
            .background(.themeRaised)
            .task {
                UIAccessibility.post(notification: .announcement, argument: text)
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { expired = true }
            }
        }
    }
}
