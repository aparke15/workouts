import SwiftUI
import WorkoutDomain
import WorkoutStore

/// Corrections opened from the shared editor sheet (`Editor.correction`).
enum CorrectionRoute {
    /// A logged or skipped set of the running workout.
    case workoutSet(WorkoutTarget, plan: RecordValue, exercise: RecordValue, log: RecordValue, type: String?)
    /// A completed set outside a workout, from the program's week view.
    case completed(RecordValue)
    /// Set counts, sides and permanent replacement for one planned week.
    case exercise(TrainingProgram, RecordValue, week: Int)
    /// A permanent replacement chosen from the running workout's options.
    case replaceInWorkout(WorkoutTarget, TrainingProgram, RecordValue)
}

struct CorrectionEditor: View {
    let route: CorrectionRoute

    var body: some View {
        switch route {
        case let .workoutSet(target, plan, exercise, log, type):
            WorkoutSetCorrectionView(target: target, plan: plan, exercise: exercise, log: log, type: type)
        case .completed(let log):
            SetCorrectionView(log: log, inline: false)
        case let .exercise(program, exercise, week):
            ExerciseSettingsView(program: program, exercise: exercise, week: week)
        case let .replaceInWorkout(target, program, exercise):
            ScrollView {
                ReplaceExerciseForm(exercise: exercise,
                                    from: ReplaceExerciseForm.firstWeek(program, exercise)) { name, weight in
                    model.correct(.replaceInWorkout(target, exercise: exercise.id, name: name, startWeight: weight))
                }
                .padding()
            }
            .navigationTitle("Replace exercise")
        }
    }

    @Environment(TrainingModel.self) private var model
}

// MARK: Set correction

/// Weight, reps or seconds and the set type, with Save and Clear. Shared by
/// the running workout, the program week view and exercise history.
struct SetCorrectionForm: View {
    @Environment(\.workoutTheme) private var theme
    @Environment(TrainingModel.self) private var model
    let title: String
    let exercise: RecordValue
    let log: RecordValue
    let type: String?
    let save: (SetCorrection, String?) -> Void
    let clear: () -> Void
    @State private var weight = ""
    @State private var reps = ""
    @State private var seconds = ""
    @State private var rounds = ""
    @State private var choice = SetChoice.normal
    @State private var confirmClear = false
    @FocusState private var focus: String?

    var body: some View {
        let metric = exercise.phoneMetric
        let sides = Equipment.perSide(of: exercise)
        let skipped = log["done"] == false
        WorkoutCard {
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(skipped ? "Skipped" : log.actualSummary(for: exercise))
                    .font(.subheadline).foregroundStyle(theme.dim)
                    .accessibilityIdentifier("correction.current")
                switch metric {
                case .weighted:
                    let label = "Weight (\(exercise.unit))" + (sides["weight"] == true ? " per side" : "")
                    Text(label).font(.subheadline.bold())
                    WorkoutField(label: label, id: "correction.weight", prompt: "Weight", text: $weight,
                                 focus: $focus, keyboard: .decimalPad)
                    let repsLabel = "Reps" + (sides["amount"] == true ? " per side" : "")
                    Text(repsLabel).font(.subheadline.bold())
                    WorkoutField(label: repsLabel, id: "correction.reps", prompt: "Reps", text: $reps,
                                 focus: $focus, keyboard: .numberPad)
                case .repsOnly:
                    let repsLabel = "Reps" + (sides["amount"] == true ? " per side" : "")
                    Text(repsLabel).font(.subheadline.bold())
                    WorkoutField(label: repsLabel, id: "correction.reps", prompt: "Reps", text: $reps,
                                 focus: $focus, keyboard: .decimalPad)
                case .time:
                    let label = "Seconds" + (sides["amount"] == true ? " per side" : "")
                    Text(label).font(.subheadline.bold())
                    WorkoutField(label: label, id: "correction.seconds", prompt: "Seconds", text: $seconds,
                                 focus: $focus, keyboard: .decimalPad)
                case .interval:
                    if let timer = IntervalTimer(exercise["timer"]) {
                        switch timer.resultKind {
                        case "amrap":
                            intervalInput("Rounds", id: "correction.rounds", text: $rounds)
                            intervalInput("Extra reps", id: "correction.reps", text: $reps)
                        case "emom":
                            intervalInput("Rounds done (of \(timer.emomRounds))", id: "correction.rounds", text: $rounds)
                        case "tabata":
                            intervalInput("Reps in lowest round", id: "correction.reps", text: $reps)
                        default:
                            intervalInput("Seconds", id: "correction.seconds", text: $seconds)
                        }
                    }
                case nil: EmptyView()
                }
                if let metric, metric != .interval {
                    Picker("Set type", selection: $choice) {
                        ForEach([SetChoice.normal] + SetRules.allowedTypes(metric.rawValue)
                            .compactMap(SetChoice.init(rawValue:)), id: \.self) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(theme.ink)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("correction.type")
                }
                if metric != nil {
                    Button(skipped ? "Log set" : "Save correction") {
                        if let actual { save(actual, metric == .interval ? nil : choice.resolved(nil)) }
                    }
                    .buttonStyle(WorkoutButtonStyle(variant: .primary))
                    .disabled(actual == nil || model.saving)
                    .accessibilityIdentifier("correction.save")
                    Button(skipped ? "Reopen set" : "Clear set", role: .destructive) { confirmClear = true }
                        .buttonStyle(WorkoutButtonStyle(variant: .danger))
                        .disabled(model.saving)
                        .accessibilityIdentifier("correction.clear")
                }
                Text(metric == .interval
                     ? "Changing the result keeps the timer settings. You can undo right after saving."
                     : "Later goals follow the corrected set. You can undo right after saving.")
                    .font(.footnote).foregroundStyle(theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(model.saving)
        .onChange(of: log, initial: true) { fill() }
        .onChange(of: [weight, reps, seconds, rounds, choice.rawValue]) {
            // A failed save or clear can be retried only while its draft is unchanged.
            // A changed draft must go through validation or a new clear confirmation.
            if model.corrections.retry != nil {
                model.corrections.retry = nil
                model.corrections.failure = nil
            }
        }
        .alert(skipped ? "Reopen this set?" : "Clear this set?", isPresented: $confirmClear) {
            Button("Keep set", role: .cancel) {}
            Button(skipped ? "Reopen" : "Clear", role: .destructive) { clear() }
        } message: {
            Text("The set becomes open again and later goals are recalculated. You can undo right after.")
        }
    }

    @ViewBuilder private func intervalInput(_ title: String, id: String, text: Binding<String>) -> some View {
        Text(title).font(.subheadline.bold())
        WorkoutField(label: title, id: id, prompt: title, text: text, focus: $focus, keyboard: .decimalPad)
    }

    private var actual: SetCorrection? {
        var value: SetCorrection?
        switch exercise.phoneMetric {
        case .weighted:
            if let w = weight.weight, let r = reps.repCount() { value = .weighted(weight: w, reps: r) }
        case .repsOnly:
            value = reps.amount.map(SetCorrection.repsOnly)
        case .time:
            value = seconds.amount.map(SetCorrection.time)
        case .interval:
            guard let timer = IntervalTimer(exercise["timer"]),
                  let result = IntervalActual(timer: timer, rounds: rounds.amount, reps: reps.amount,
                                              seconds: seconds.amount) else { return nil }
            value = .interval(result)
        case nil:
            value = nil
        }
        guard let value, value.isValid else { return nil }
        return value
    }

    private func fill() {
        choice = SetChoice.named(type)
        weight = ""
        reps = ""
        seconds = ""
        rounds = ""
        guard log["done"] == true, let metric = exercise.phoneMetric,
              let current = SetCorrection(log: log, metric: metric, timer: IntervalTimer(exercise["timer"])) else { return }
        switch current {
        case let .weighted(w, r):
            weight = RecordValue.numeric(w).entryText
            reps = String(r)
        case .repsOnly(let r): reps = RecordValue.numeric(r).entryText
        case .time(let s): seconds = RecordValue.numeric(s).entryText
        case .interval(let actual):
            let fields = actual.fields
            rounds = fields["actualRounds"]?.entryText ?? ""
            reps = fields["actualReps"]?.entryText ?? ""
            seconds = fields["actualTime"]?.entryText ?? ""
        }
    }
}

private struct WorkoutSetCorrectionView: View {
    @Environment(TrainingModel.self) private var model
    let target: WorkoutTarget
    let plan: RecordValue
    let exercise: RecordValue
    let log: RecordValue
    let type: String?

    var body: some View {
        ScrollView {
            SetCorrectionForm(title: "\(exercise["name"].text ?? "") · Set \(plan["setNumber"].formatted)",
                              exercise: exercise, log: log, type: type) { actual, choice in
                model.correct(.editWorkoutSet(target, plan: plan.id, actual, type: choice))
            } clear: {
                model.correct(.clearWorkoutSet(target, plan: plan.id))
            }
            .padding()
        }
        .navigationTitle("Correct set")
    }
}

/// Correct a completed set outside a workout.
///
/// Exercise history can present it in its own sheet:
///
///     .sheet(item: $correcting) { log in
///         NavigationStack { SetCorrectionView(log: log) }
///     }
///
/// `log` is a live `setLogs` row, such as one from `RepsHistory.Session.logs`.
/// Saving closes the sheet through `onDone` and the dismiss action, posts the
/// root Undo notice and bumps `historyRevision`. Failures stay in this view
/// with Retry, since a root alert cannot appear over another sheet.
struct SetCorrectionView: View {
    @Environment(TrainingModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workoutTheme) private var theme
    let log: RecordValue
    var inline = true
    var onDone: () -> Void = {}
    @State private var reviewed: CompletedSet?
    @State private var loaded = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !loaded {
                    ProgressView("Opening set")
                } else if let reviewed {
                    Text("\(reviewed.programName) · Week \(reviewed.week) · \(reviewed.dayName)")
                        .font(.subheadline).foregroundStyle(theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                    if let blocked = reviewed.blocked {
                        Text(blocked == .workoutRunning
                             ? "Finish or discard the running workout to correct this set."
                             : "Reopen this program to correct its sets.")
                            .accessibilityIdentifier("correction.blocked")
                    } else {
                        SetCorrectionForm(
                            title: "\(reviewed.exercise["name"].text ?? "") · Set \(reviewed.setNumber)",
                            exercise: reviewed.exercise, log: reviewed.log, type: reviewed.type
                        ) { actual, choice in
                            model.correct(.editSet(reviewed, actual, type: choice), inline: inline) { finish() }
                        } clear: {
                            model.correct(.clearSet(reviewed), inline: inline) { finish() }
                        }
                    }
                } else {
                    Text("This set changed or can’t be corrected on the phone.")
                        .accessibilityIdentifier("correction.unavailable")
                }
                if inline, let failure = model.corrections.failure {
                    Text(failure).foregroundStyle(theme.bad).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("correction.failure")
                    if let retry = model.corrections.retry {
                        Button("Retry") { retry() }
                            .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                            .disabled(model.saving)
                            .accessibilityIdentifier("correction.retry")
                    }
                }
            }
            .padding()
        }
        .navigationTitle("Correct set")
        .toolbar {
            if inline {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly).tint(theme.ink).disabled(model.saving)
                }
            }
        }
        .task(id: log) {
            reviewed = try? await model.completedSet(for: log)
            loaded = true
        }
        .onDisappear {
            if inline {
                model.corrections.failure = nil
                model.corrections.retry = nil
            }
        }
    }

    private func finish() {
        onDone()
        if inline { dismiss() }
    }
}

// MARK: Exercise settings

/// Week-only or future set counts, per-side choices and permanent replacement for one exercise.
struct ExerciseSettingsView: View {
    @Environment(TrainingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    let program: TrainingProgram
    let exercise: RecordValue
    let week: Int
    @State private var change: Int?
    @State private var weightSide = false
    @State private var amountSide = false
    @State private var replacing = false

    var body: some View {
        let progress = program.progress
        let id = program.program.id
        let name = exercise["name"].text ?? ""
        let count = exercise.setCount(week: week)
        let logged = Set(progress.logs.compactMap { $0["setPlanId"].key })
        let removable = progress.plans.contains {
            $0["exerciseId"] == exercise["id"] && $0["week"].int == week && !logged.contains($0.id)
        }
        let metric = exercise.phoneMetric
        let stored = PerSideChoice.stored(metric: exercise["metric"].text ?? "", weight: weightSide, amount: amountSide)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(name).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
                WorkoutCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Week \(week) · \(count) \(count == 1 ? "set" : "sets")").font(.headline)
                            .accessibilityIdentifier("exercise.sets.count")
                        Button("Add a set", systemImage: "plus") { change = 1 }
                            .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                            .disabled(count >= Limits.sets || model.saving)
                            .accessibilityIdentifier("exercise.sets.add")
                        Button("Remove a set", systemImage: "minus") { change = -1 }
                            .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                            .disabled(!removable || model.saving)
                            .accessibilityIdentifier("exercise.sets.remove")
                            .accessibilityHint(removable ? "Removes an open set" : "Every set this week is logged")
                        Text("Logged sets are never removed. Choose whether the change is for this week only or this week and every later week.")
                            .font(.footnote).foregroundStyle(theme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if model.canEditPrograms, let metric, metric != .interval {
                    WorkoutCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Sides").font(.headline)
                            if metric == .weighted {
                                Toggle("Weight per side", isOn: $weightSide).frame(minHeight: 44)
                                    .accessibilityIdentifier("exercise.side.weight")
                            }
                            Toggle(metric == .time ? "Seconds per side" : "Reps per side", isOn: $amountSide)
                                .frame(minHeight: 44)
                                .accessibilityIdentifier("exercise.side.amount")
                            if PerSideChoice.isGuessed(exercise) {
                                Text("Guessed from the name. Saving keeps your choice.")
                                    .font(.footnote).foregroundStyle(theme.dim)
                            }
                            Button("Save sides") {
                                model.correct(.perSide(program: id, exercise: exercise, weight: weightSide,
                                                       amount: amountSide))
                            }
                            .buttonStyle(WorkoutButtonStyle(variant: .primary))
                            .disabled(stored == nil || stored == exercise["perSide"] || model.saving)
                            .accessibilityIdentifier("exercise.side.save")
                        }
                        .tint(theme.ink)
                    }
                }
                if model.canEditPrograms, !exercise.has("swapOf"), metric != nil {
                    WorkoutCard {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Replace permanently").font(.headline)
                            if replacing {
                                ReplaceExerciseForm(exercise: exercise,
                                                    from: ReplaceExerciseForm.firstWeek(program, exercise)) { title, weight in
                                    model.correct(.replace(program: id, exercise: exercise, name: title,
                                                           startWeight: weight))
                                }
                            } else {
                                Text("Logged sets stay with \(name). The replacement takes over the remaining weeks.")
                                    .font(.footnote).foregroundStyle(theme.dim)
                                    .fixedSize(horizontal: false, vertical: true)
                                Button("Choose replacement") { replacing = true }
                                    .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                                    .accessibilityIdentifier("exercise.replace")
                            }
                        }
                    }
                }
            }
            .padding()
        }
        .background(theme.base)
        .navigationTitle("Exercise settings")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: exercise, initial: true) {
            let sides = Equipment.perSide(of: exercise)
            weightSide = sides["weight"] == true
            amountSide = sides["amount"] == true
        }
        .confirmationDialog(change == 1 ? "Add a set" : "Remove a set", isPresented: Binding(
            get: { change != nil }, set: { if !$0 { change = nil } }
        ), titleVisibility: .visible, presenting: change) { delta in
            Button("Week \(week) only") {
                model.correct(.changeSets(program: id, exercise: exercise, week: week, delta: delta, scope: .week))
            }
            .accessibilityIdentifier("exercise.sets.week")
            if week < progress.weeks {
                Button("Week \(week) and later weeks") {
                    model.correct(.changeSets(program: id, exercise: exercise, week: week, delta: delta,
                                              scope: .future))
                }
                .accessibilityIdentifier("exercise.sets.future")
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Later goals are recalculated. You can undo right after.")
        }
    }
}

/// A new name for the slot, library suggestions and an optional start weight
/// filled from history when the conventions match.
struct ReplaceExerciseForm: View {
    @Environment(TrainingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    let exercise: RecordValue
    /// Nil when nothing is logged yet: the exercise is renamed in place.
    let from: Int?
    let save: (String, Double?) -> Void
    @State private var name = ""
    @State private var weight = ""
    @State private var showCues = false
    @State private var histories: [RepsHistory] = []
    @FocusState private var focus: String?

    /// The first week the replacement trains, as the store decides it. Nil renames in place.
    static func firstWeek(_ program: TrainingProgram, _ exercise: RecordValue) -> Int? {
        let progress = program.progress
        let logs = progress.logs.filter { $0["exerciseId"] == exercise["id"] }
        guard !logs.isEmpty else { return nil }
        let loggedNow = logs.contains { $0["week"].int == progress.currentWeek }
        return max(exercise["activeFromWeek"].int ?? 1, progress.currentWeek + (loggedNow ? 1 : 0))
    }

    var body: some View {
        let library = model.library
        let metric = exercise["metric"].text ?? "weight_reps"
        let original = exercise["name"].text ?? ""
        VStack(alignment: .leading, spacing: 12) {
            Text(from.map { "From week \($0), the replacement takes this slot. Logged sets stay with \(original)." }
                 ?? "Nothing is logged yet. \(original) is renamed for every week.")
                .font(.footnote).foregroundStyle(theme.dim)
                .fixedSize(horizontal: false, vertical: true)
            Text("Replacement name").font(.subheadline.bold())
            WorkoutField(label: "Replacement name", id: "replace.name", prompt: "Name", text: $name, focus: $focus)
                .autocorrectionDisabled()
            LibraryHelp(match: library.match(name, metric: metric),
                        similar: name.trimmed.isEmpty ? library.swaps(for: original, metric: metric) : [],
                        headingStyle: AnyShapeStyle(theme.dim), showCues: $showCues) {
                name = $0.name
                focus = nil
            }
            .tint(theme.ink)
            HistoryFills(exercise: Swaps.differentExercise(exercise, name: name, startWeight: nil),
                         histories: histories) { load, _ in
                weight = RecordValue.numeric(load).entryText
            }
            if exercise.phoneMetric == .weighted {
                let label = "Starting weight (\(exercise.unit))"
                Text(label).font(.subheadline.bold())
                WorkoutField(label: label, id: "replace.weight", prompt: "Optional", text: $weight, focus: $focus,
                             keyboard: .decimalPad)
            }
            Button("Replace exercise") {
                save(name.trimmed, exercise.phoneMetric == .weighted ? weight.weight : nil)
            }
            .buttonStyle(WorkoutButtonStyle(variant: .primary))
            .disabled(!name.validName || (!weight.trimmed.isEmpty && weight.weight == nil) || model.saving)
            .accessibilityIdentifier("replace.save")
        }
        .loadingHistories($histories)
    }
}

/// The last and best weights for a name done before. A fill transfers only
/// when its per-side convention matches. Otherwise it is labeled and left for
/// the person to type. Nothing appears without history. Load `histories`
/// with `.loadingHistories` on a parent that is always shown.
struct HistoryFills: View {
    @Environment(\.workoutTheme) private var theme
    let exercise: RecordValue
    let histories: [RepsHistory]
    var fillsReps = false
    let use: (Double, Double) -> Void

    var body: some View {
        let metric = exercise["metric"].text ?? ""
        let name = exercise["name"].text ?? ""
        let fills = exercise.phoneMetric == .weighted
            ? DoneBefore.exact(histories, name: name, metric: metric).flatMap({ $0.metric == metric ? $0 : nil }).map {
                HistoryFill.fills($0, unit: exercise.unit).filter { $0.weight != nil }
            } ?? [] : []
        if !fills.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(fillsReps ? "Goal from history" : "Starting weight from history")
                    .font(.subheadline.bold()).foregroundStyle(theme.dim)
                ForEach(fills, id: \.kind) { fill in
                    let title = (fill.kind == .last ? "Last" : "Best")
                        + " · \(RecordValue.numeric(fill.weight ?? 0).formatted) \(exercise.unit)"
                        + (fill.weightPerSide ? " per side" : "")
                        + (fill.reps.map { " × \(RecordValue.numeric($0).formatted)" } ?? "")
                        + (fill.repsPerSide ? " reps per side" : "")
                    if fill.transfers(to: exercise), let weight = fill.weight, let reps = fill.reps {
                        Button("Use " + title) { use(weight, reps) }
                            .buttonStyle(WorkoutButtonStyle(variant: .ghost, size: .small, expand: false))
                            .accessibilityIdentifier((fillsReps ? "goal.fill." : "history.fill.") + fill.kind.rawValue)
                    } else {
                        Text(title + " · different counting method")
                            .font(.footnote).foregroundStyle(theme.dim)
                    }
                }
            }
        }
    }
}

private struct LoadingHistories: ViewModifier {
    @Environment(TrainingModel.self) private var model
    @Binding var histories: [RepsHistory]

    func body(content: Content) -> some View {
        content.task(id: model.historyRevision) {
            // Optional suggestions. A failed read shows none.
            let past = try? await model.history(LocalDates(calendar: .current))
            if !Task.isCancelled { histories = past?.exerciseHistories ?? [] }
        }
    }
}

extension View {
    /// Exercise histories for suggestions, reloaded after every committed change.
    func loadingHistories(_ histories: Binding<[RepsHistory]>) -> some View {
        modifier(LoadingHistories(histories: histories))
    }
}

/// Web `ExerciseForm` "done before": names with history matching what is typed.
/// Tapping one fills the name and how it was logged. A name already done this
/// way shows its last time instead.
struct DoneBeforeNames: View {
    @Environment(\.workoutTheme) private var theme
    let name: String
    let metric: String
    let histories: [RepsHistory]
    let pick: (RepsHistory) -> Void

    var body: some View {
        let matches = DoneBefore.names(histories, typed: name, metric: metric)
        if let known = DoneBefore.exact(histories, name: name, metric: metric), let note = HistoryText.note(known) {
            Label(note, systemImage: "clock.arrow.circlepath")
                .font(.subheadline).foregroundStyle(theme.dim)
                .accessibilityIdentifier("doneBefore.note")
        }
        if !matches.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Done before").font(.subheadline.bold()).foregroundStyle(theme.dim)
                ForEach(matches) { history in
                    Button {
                        pick(history)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(history.name)
                            if let note = HistoryText.note(history) {
                                Text(note).font(.footnote).foregroundStyle(theme.dim)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(history.name)
                    .accessibilityValue(HistoryText.note(history) ?? "")
                    .accessibilityHint("Fills the name with an exercise you have logged")
                    .accessibilityIdentifier("doneBefore.\(history.id.string ?? history.name)")
                }
            }
        }
    }
}

// MARK: Undo notice

/// The height of the tab bar or the pinned Log set button. The Undo notice
/// sits above it.
struct BottomBarHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// A five second Undo offer for the latest correction, over the page and above
/// the tab bar or the pinned Log set button. It never moves either of them, so
/// a tap meant for Undo can't land on a tab (web floats its toast too). Also
/// the alert for a correction that found its rows changed.
struct CorrectionFeedback: ViewModifier {
    @Environment(TrainingModel.self) private var model
    @State private var barHeight: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onPreferenceChange(BottomBarHeight.self) { [$barHeight] height in $barHeight.wrappedValue = height }
            .overlay(alignment: .bottom) {
                if let notice = model.corrections.notice {
                    CorrectionNotice(text: notice, receipt: model.corrections.receipt)
                        .id(notice + (model.corrections.receipt.map { $0.id.uuidString } ?? ""))
                        .padding(.horizontal, 12)
                        .padding(.bottom, barHeight + 8)
                }
            }
            .alert("Couldn’t save change", isPresented: Binding(
                get: { model.corrections.problem != nil }, set: { if !$0 { model.corrections.problem = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: { Text(model.corrections.problem ?? "") }
    }
}

private struct CorrectionNotice: View {
    @Environment(TrainingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    @Environment(\.dynamicTypeSize) private var size
    /// The offer is over. The notice stays while it fades, to catch a tap that comes a moment late.
    @State private var ended = false
    let text: String
    let receipt: CorrectionReceipt?

    private static let fade: TimeInterval = 1

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout())
        layout {
            Text(text).font(.headline).foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
                .accessibilityIdentifier("correction.notice")
            if let receipt {
                Button {
                    guard !ended, receipt.id == model.corrections.receipt?.id else { return }
                    model.correct(.undo(receipt))
                } label: {
                    Text("Undo").fontWeight(.semibold).underline()
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .fixedSize()
                .disabled(model.saving || ended)
                .accessibilityHint("Undo: \(text)")
                .foregroundStyle(theme.ink)
                .accessibilityIdentifier("correction.undo")
            }
        }
        .padding(.horizontal)
        .frame(minHeight: 48)
        .background(theme.raised, in: shape)
        .overlay(shape.strokeBorder(theme.line))
        .opacity(ended ? 0 : 1)
        .background {
            // Takes the taps that miss Undo. Nothing under the notice should get them.
            Color.clear.contentShape(shape).onTapGesture {}.accessibilityHidden(true)
        }
        .task {
            try? await Task.sleep(for: .seconds(receipt == nil ? 3 : 5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: Self.fade)) { ended = true }
            var stay = Self.fade
            #if DEBUG
            if TrainingDebug.holdsEndedNotice { stay = 60 }
            #endif
            try? await Task.sleep(for: .seconds(stay))
            guard !Task.isCancelled, model.corrections.notice == text else { return }
            if receipt == nil || model.corrections.receipt?.id == receipt?.id {
                model.corrections.notice = nil
                model.corrections.receipt = nil
            }
        }
    }
}
