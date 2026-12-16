import SwiftUI
import WorkoutDomain
import WorkoutStore

struct IntervalEntry: View {
    @Environment(TrainingModel.self) private var model
    let title: String
    let exercise, plan: RecordValue
    let target: WorkoutTarget
    let timer: IntervalTimer
    let draft: IntervalActual?
    let countdown: Int
    @State private var delay: Int?
    @State private var rounds: String?
    @State private var reps: String?
    @State private var seconds: String?

    private var initial: RecordValue { .object((draft ?? IntervalActual(defaults: timer)).fields) }

    private var actual: IntervalActual? {
        func number(_ text: String?, _ key: String) -> Double? {
            guard let value = SetTimer.actual(draft: text, goal: initial[key].number),
                  (0...Double(Limits.value)).contains(value) else { return nil }
            return value
        }
        switch timer.resultKind {
        case "amrap":
            guard let count = number(rounds, "actualRounds"), let extra = number(reps, "actualReps") else { return nil }
            return .amrap(rounds: count, extraReps: extra)
        case "emom": return number(rounds, "actualRounds").map { .emom(rounds: $0) }
        case "tabata": return number(reps, "actualReps").map { .tabata(lowest: $0) }
        default: return number(seconds, "actualTime").map { .time(seconds: $0) }
        }
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Text(plan.summary(for: exercise))
                if let note = model.snapshot?.workoutNotes[exercise.id] { Label(note, systemImage: "note.text") }
                if let notes = exercise["notes"].text { Text(notes).foregroundStyle(.secondary) }
            }
            Picker("Get ready", selection: Binding(get: { delay ?? countdown }, set: { delay = $0 })) {
                Text("Off").tag(0)
                ForEach([3, 5, 10], id: \.self) { Text("\($0)s").tag($0) }
            }.accessibilityIdentifier("interval.countdown")
            Button("Start timer", systemImage: "timer") {
                guard let actual else { return }
                let id = plan.id, selected = delay
                model.save(edit: .startInterval) { tx, stamp in
                    try tx.interval(.start(actual, countdown: selected), target: target, plan: id, at: stamp.at)
                }
            }
            .accessibilityHint("Starts this set’s timer and dismisses any workout rest.")
            .disabled(actual == nil || model.blockingRepeatTap)
            switch timer.resultKind {
            case "amrap":
                input("Rounds", key: "actualRounds", $rounds)
                input("Extra reps", key: "actualReps", $reps)
            case "emom":
                input("Rounds done (of \(timer.emomRounds))", key: "actualRounds", $rounds)
            case "tabata":
                input("Reps in lowest round", key: "actualReps", $reps)
            default:
                input("Seconds", key: "actualTime", $seconds, step: 5)
            }
            if actual == nil {
                Text("Enter a number from 0 to 100000 before starting or logging.").foregroundStyle(.red)
            }
            HStack {
                Button("Log set") {
                    guard let actual else { return }
                    let id = plan.id
                    model.save(logging: true) { tx, stamp in
                        try tx.logSet(target: target, plan: id, interval: actual, stamp)
                    }
                }.buttonStyle(.borderedProminent).disabled(actual == nil)
                Spacer()
                Button("Skip set") {
                    let id = plan.id
                    model.save(logging: true) { tx, stamp in try tx.skipSet(target: target, plan: id, stamp) }
                }.buttonStyle(.bordered)
            }.controlSize(.large).disabled(model.blockingRepeatTap)
        }
    }

    private func input(_ label: String, key: String, _ value: Binding<String?>, step: Double = 1) -> some View {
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
            }
            Button { adjust(step) } label: { Image(systemName: "plus").frame(minHeight: 28) }
                .accessibilityLabel("Increase \(label.lowercased())").disabled(amount == nil)
        }.buttonStyle(.bordered).controlSize(.large)
    }
}
