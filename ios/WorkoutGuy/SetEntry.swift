import SwiftUI
import WorkoutDomain
import WorkoutStore

struct TypeOptions: View {
    let exercise: RecordValue
    let type: String?
    let pick: (SetChoice) -> Void

    var body: some View {
        let allowed = SetRules.allowedTypes(exercise["metric"].text ?? "")
        ForEach([SetChoice.normal] + allowed.compactMap(SetChoice.init(rawValue:)), id: \.self) { option in
            Button { pick(option) } label: {
                if option == SetChoice.named(type) { Label(option.title, systemImage: "checkmark") }
                else { Text(option.title) }
            }
            .accessibilityHint(option.hint)
        }
    }
}

struct SetEntry: View {
    @Environment(TrainingModel.self) private var model
    let title: String
    let plan, exercise: RecordValue
    let target: WorkoutTarget
    let open: Int
    let lastWeight: Double?
    let plannedType: String?
    let previous: Double?
    @Binding var editedPlan: RecordKey?
    @State private var choice = SetChoice.planned
    @State private var weight = ""
    @State private var reps = ""
    @State private var seconds: String?
    @State private var timer = SetTimer()
    @FocusState private var focused: Bool

    var body: some View {
        let goal = Goals.effective(plan)
        let weighted = exercise.phoneMetric == .weighted
        let timed = exercise.phoneMetric == .time
        let paused = model.snapshot?.session?.pausedAt != nil
        let actualTime = SetTimer.actual(draft: seconds, goal: goal["time"].number)
        let selected = choice
        let type = selected.resolved(plannedType)
        let suggestion = previous.map { SetRules.dropWeight(from: $0, increment: exercise["progression"]["increment"].number ?? 0, unit: exercise.unit) }
        let initial = suggestion ?? goal["weight"].number ?? lastWeight ?? 0
        let w = weight.isEmpty ? initial : weight.weight
        let r = reps.isEmpty ? (goal["reps"].number ?? 0) : reps.amount
        let side = Equipment.perSide(of: exercise)
        let label = side["amount"] == true ? "Reps per side" : "Reps"
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        if type == "drop", let suggestion {
                            Text("Set \(plan["setNumber"].formatted) · Drop ≈ \(RecordValue.numeric(suggestion).formatted) \(exercise.unit)")
                        } else {
                            Text(plan.summary(for: exercise, type: type))
                        }
                    }
                    Spacer()
                    Menu {
                        TypeOptions(exercise: exercise, type: type) { choice = $0 }
                    } label: {
                        Label(SetChoice.named(type).title, systemImage: "chevron.down.circle")
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Set \(plan["setNumber"].formatted), \(SetChoice.named(type).title), change type")
                    .accessibilityIdentifier("workout.setType")
                    .disabled(paused)
                    Button {
                        model.editor = .swap(target, exercise, open)
                    } label: {
                        Label("Swap for today", systemImage: "arrow.left.arrow.right")
                            .labelStyle(.iconOnly).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.borderless).disabled(paused)
                }
                if let type {
                    Text(type == "failure" ? "To failure" : SetChoice.named(type).hint)
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let note = model.snapshot?.workoutNotes[exercise.id] {
                    Label(note, systemImage: "note.text")
                }
                if weighted && side["weight"] == true {
                    Text("Weight per side").foregroundStyle(.secondary)
                }
            }
            if weighted {
                HStack {
                    Text("Weight (\(exercise.unit))")
                    TextField(RecordValue.numeric(initial).formatted, text: $weight)
                        .keyboardType(.decimalPad).accessibilityLabel("Actual weight").accessibilityIdentifier("actual.weight")
                    let increment = exercise["progression"]["increment"].number ?? 0
                    ForEach([-1, 1], id: \.self) { sign in
                        Button {
                            let next = (w ?? 0) + Double(sign) * (increment > 0 ? increment : 5)
                            weight = RecordValue.numeric(min(Double(Limits.value), max(0, (next * 100).rounded() / 100))).entryText
                        } label: {
                            Image(systemName: sign > 0 ? "plus" : "minus").frame(width: 44, height: 44)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(sign > 0 ? "Increase weight" : "Decrease weight")
                    }
                }
                .multilineTextAlignment(.trailing).focused($focused).disabled(paused)
                if let w, let set = model.snapshot?.equipment.plates(for: exercise) {
                    PlateLine(set: set, unit: exercise.unit, weight: w, draft: $weight).disabled(paused)
                }
            }
            if timed {
                TimedInput(draft: $seconds, timer: $timer, goal: goal["time"].number,
                           perSide: side["amount"] == true, countdown: model.snapshot?.countdown ?? 0)
            } else {
                HStack {
                    Text(label)
                    TextField(RecordValue.numeric(goal["reps"].number ?? 0).formatted, text: $reps)
                        .keyboardType(weighted ? .numberPad : .decimalPad)
                        .accessibilityLabel(side["amount"] == true ? "Actual reps per side" : "Actual reps")
                        .accessibilityIdentifier("actual.reps")
                }
                .multilineTextAlignment(.trailing).focused($focused).disabled(paused)
            }
            HStack {
                Button("Log set") {
                    if timed {
                        guard let actualTime else { return }
                        let id = plan.id
                        model.save(logging: true) { tx, stamp in
                            try tx.logSet(target: target, plan: id, seconds: actualTime, type: selected, stamp)
                        }
                        return
                    }
                    guard let r else { return }
                    focused = false
                    let id = plan.id
                    if weighted {
                        guard let w, let count = Int(exactly: r) else { return }
                        model.save(logging: true) { tx, stamp in
                            try tx.logSet(target: target, plan: id, weight: w, reps: count, type: selected, stamp)
                        }
                    } else {
                        model.save(logging: true) { tx, stamp in try tx.logSet(target: target, plan: id, reps: r, type: selected, stamp) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(timed ? actualTime == nil : r == nil || (weighted && (w == nil || r.flatMap { Int(exactly: $0) } == nil)))
                Spacer()
                Button("Skip set") {
                    focused = false
                    let id = plan.id
                    model.save(logging: true) { tx, stamp in try tx.skipSet(target: target, plan: id, stamp) }
                }
                .buttonStyle(.bordered)
            }
            .controlSize(.large)
            .disabled(paused || model.blockingRepeatTap)
            .onChange(of: choice != .planned || !weight.isEmpty || !reps.isEmpty || seconds != nil || timer.running,
                      initial: true) { _, editing in
                editedPlan = editing ? plan.id : nil
            }
            // Below the buttons, so opening cues or a long note never moves Log set.
            ExerciseGuidanceRow(exercise: exercise)
        }
    }
}
