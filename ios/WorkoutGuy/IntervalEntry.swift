import SwiftUI
import WorkoutDomain
import WorkoutStore

struct IntervalEntry: View {
    @Environment(TrainingModel.self) private var model
    let title: String
    let log: IntervalLog
    let countdown: Int
    let logPinned: Bool
    let logRow: ViewMarker
    let logBottom: (CGFloat) -> Void

    var body: some View {
        @Bindable var draft = log.draft
        let plan = log.plan, exercise = log.exercise, target = log.target, timer = log.timer
        let actual = log.actual
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(plan.summary(for: exercise))
                if let note = model.snapshot?.workoutNotes[exercise.id] { Label(note, systemImage: "note.text") }
                if let notes = exercise["notes"].text { Text(notes).foregroundStyle(.themeDim) }
            }
            Picker("Get ready", selection: Binding(get: { draft.delay ?? countdown }, set: { draft.delay = $0 })) {
                ForEach(IntervalTimer.countdownOptions, id: \.self) { seconds in
                    Text(seconds == 0 ? "Off" : "\(seconds)s").tag(seconds)
                }
            }.accessibilityIdentifier("interval.countdown")
            Button("Start timer", systemImage: "timer") {
                guard let actual else { return }
                let id = plan.id, selected = draft.delay
                model.save(edit: .startInterval) { tx, stamp in
                    try tx.interval(.start(actual, countdown: selected), target: target, plan: id, at: stamp.at)
                }
            }
            .buttonStyle(WorkoutButtonStyle(variant: .secondary))
            .accessibilityHint("Starts this set’s timer and dismisses any workout rest.")
            .disabled(actual == nil || model.blockingRepeatTap)
            switch timer.resultKind {
            case "amrap":
                input("Rounds", key: "actualRounds", $draft.rounds)
                input("Extra reps", key: "actualReps", $draft.reps)
            case "emom":
                input("Rounds done (of \(timer.emomRounds))", key: "actualRounds", $draft.rounds)
            case "tabata":
                input("Reps in lowest round", key: "actualReps", $draft.reps)
            default:
                input("Seconds", key: "actualTime", $draft.seconds, step: 5)
            }
            if actual == nil {
                Text("Enter a number from 0 to 100000 before starting or logging.").foregroundStyle(.themeBad)
            }
            HStack {
                if !logPinned {
                    LogIntervalButton(log: log)
                    Spacer()
                }
                Button("Skip set") {
                    let id = plan.id
                    model.save(logging: true) { tx, stamp in try tx.skipSet(target: target, plan: id, stamp) }
                }.buttonStyle(WorkoutButtonStyle(variant: .secondary, expand: false))
            }
            .disabled(model.blockingRepeatTap)
            .background { logRow }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { logBottom($0) }
        }
    }

    private func input(_ label: String, key: String, _ value: Binding<String?>, step: Double = 1) -> some View {
        let initial = log.initial
        let text = Binding(get: { value.wrappedValue ?? initial[key].entryText }, set: { value.wrappedValue = $0 })
        let amount = SetTimer.actual(draft: value.wrappedValue, goal: initial[key].number)
        func adjust(_ delta: Double) {
            guard let amount else { return }
            let n = min(Double(Limits.value), max(0, amount + delta))
            value.wrappedValue = RecordValue.numeric((100 * n).rounded() / 100).entryText
        }
        return HStack {
            Button { adjust(-step) } label: { Image(systemName: "minus").frame(minHeight: 28) }
                .accessibilityLabel("Decrease \(label.lowercased())").disabled(amount == nil)
            VStack {
                Text(label).font(.subheadline)
                TextField("0", text: text).keyboardType(.decimalPad).multilineTextAlignment(.center)
                    .font(.title2.monospacedDigit()).accessibilityLabel(label)
                    .accessibilityIdentifier("interval.\(key)")
            }.editsOnTap(reach: 0)
            Button { adjust(step) } label: { Image(systemName: "plus").frame(minHeight: 28) }
                .accessibilityLabel("Increase \(label.lowercased())").disabled(amount == nil)
        }.buttonStyle(.bordered).controlSize(.large)
    }
}
