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

struct SetEntry<Details: View>: View {
    @Environment(TrainingModel.self) private var model
    let title: String
    let log: SetLog
    let open: Int
    let logPinned: Bool
    /// The Log set row on screen, pinned or not, and its bottom.
    let logRow: ViewMarker
    let logBottom: (CGFloat) -> Void
    @ViewBuilder let details: () -> Details
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.workoutTheme) private var theme
    @FocusState private var focused: String?

    var body: some View {
        Section { entry }
    }

    private var entry: some View {
        @Bindable var draft = log.draft
        let plan = log.plan, exercise = log.exercise, target = log.target
        let goal = log.goal, weighted = log.weighted, timed = log.timed
        let paused = model.snapshot?.session?.pausedAt != nil
        let type = draft.choice.resolved(log.plannedType)
        let suggestion = log.suggestion, initial = log.initialWeight
        let w = log.weight, r = log.reps
        let side = Equipment.perSide(of: exercise)
        let label = side["amount"] == true ? "Reps per side" : "Reps"
        // Keep guidance in the same list row when Dynamic Type resizes the
        // controls. Its buttons stay below Log, even with expanded cues.
        return VStack(spacing: 0) {
            WorkoutCard(active: true) {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        let summary = if type == "drop", let suggestion {
                            "Set \(plan["setNumber"].formatted) · Drop ≈ \(RecordValue.numeric(suggestion).formatted) \(exercise.unit)"
                        } else {
                            plan.summary(for: exercise, type: type)
                        }
                        WorkoutDayHeader(title: title, subtitle: summary) {
                            Menu {
                                TypeOptions(exercise: exercise, type: type) { draft.choice = $0 }
                            } label: {
                                HStack {
                                    Image(systemName: "chevron.down.circle")
                                    Text(SetChoice.named(type).title)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(minWidth: 44, minHeight: 44)
                            }
                            .buttonStyle(.plain)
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
                            .accessibilityIdentifier("workout.swap")
                        }
                        if !timed, let range = exercise["repRange"].text, !range.isEmpty {
                            Text("Target range: \(range) \(side["amount"] == true ? "reps per side" : "reps")")
                                .font(.subheadline.bold())
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("workout.range")
                        }
                        if let type {
                            Text(type == "failure" ? "To failure" : SetChoice.named(type).hint)
                                .font(.footnote).foregroundStyle(.themeDim)
                        }
                        if let note = model.snapshot?.workoutNotes[exercise.id] {
                            Label(note, systemImage: "note.text")
                        }
                        if weighted && side["weight"] == true {
                            Text("Weight per side").foregroundStyle(theme.dim)
                        }
                    }
                    if weighted {
                        let increment = exercise["progression"]["increment"].number ?? 0
                        WorkoutSetRow(title: "Weight (\(exercise.unit))", label: "Actual weight", id: "actual.weight",
                                      suggestion: RecordValue.numeric(initial).entryText, draft: $draft.weight,
                                      focus: $focused, keyboard: .decimalPad) { sign in
                            let next = (w ?? 0) + Double(sign) * (increment > 0 ? increment : 5)
                            draft.weight = RecordValue.numeric(min(Double(Limits.value), max(0, (next * 100).rounded() / 100))).entryText
                        }
                        .disabled(paused)
                        if let w, let set = model.snapshot?.equipment.plates(for: exercise) {
                            PlateLine(set: set, unit: exercise.unit, weight: w, draft: $draft.weight)
                                .buttonStyle(.borderless).disabled(paused)
                        }
                    }
                    if timed {
                        TimedInput(draft: $draft.seconds, timer: $draft.timer, goal: goal["time"].number,
                                   perSide: side["amount"] == true, countdown: model.snapshot?.countdown ?? 0)
                    } else {
                        WorkoutSetRow(title: label, label: side["amount"] == true ? "Actual reps per side" : "Actual reps",
                                      id: "actual.reps", suggestion: RecordValue.numeric(goal["reps"].number ?? 0).entryText,
                                      draft: $draft.reps, focus: $focused, keyboard: weighted ? .numberPad : .decimalPad) { sign in
                            // Step the displayed decimal, avoiding binary tails such as 4.1 - 1.
                            let current = Decimal(string: String(r ?? 0), locale: Locale(identifier: "en_US_POSIX")) ?? 0
                            let next = min(Decimal(Limits.value), max(0, current + Decimal(sign)))
                            draft.reps = NSDecimalNumber(decimal: next).stringValue
                                .replacingOccurrences(of: ".", with: Locale.current.decimalSeparator ?? ".")
                        }
                        .disabled(paused)
                    }
                    let actions = typeSize >= .accessibility2 ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
                    actions {
                        if !logPinned { LogSetButton(log: log) }
                        Button("Skip set") {
                            focused = nil
                            let id = plan.id
                            model.save(logging: true) { tx, stamp in try tx.skipSet(target: target, plan: id, stamp) }
                        }
                        .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                        .accessibilityIdentifier("workout.skip")
                    }
                    .disabled(paused || model.blockingRepeatTap)
                    .background { logRow }
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { logBottom($0) }
                }
            }
            // Keep the active stroke inside the grouped list’s rounded mask.
            .padding(.vertical, 12)
            VStack(alignment: .leading, spacing: 8) {
                ExerciseGuidanceRow(exercise: exercise)
            }
            .padding(.horizontal, 16)
            .tint(theme.ink)
            details()
        }
        // A List can propose the previous row height during a Dynamic Type
        // transition. Measure the whole group at its natural height instead.
        .fixedSize(horizontal: false, vertical: true)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }
}
