import SwiftUI
import WorkoutDomain
import WorkoutStore

extension SetChoice {
    var title: String {
        switch self {
        case .planned: "As planned"
        case .normal: "Normal"
        case .warmup: "Warm-up"
        case .drop: "Drop set"
        case .failure: "To failure"
        case .amrap: "AMRAP"
        }
    }

    var hint: String {
        switch self {
        case .planned, .normal: ""
        case .warmup: "Logged, but excluded from work totals and progression."
        case .drop: "Lighter, with no rest before it. Counts as work, without a goal check."
        case .failure: "Go as far as you can."
        case .amrap: "As many reps as possible. Goal reps are the minimum."
        }
    }

    static func named(_ type: String?) -> Self {
        type.flatMap(Self.init(rawValue:)) ?? .normal
    }
}

extension TrainingDay {
    func title(_ exercise: RecordValue) -> String {
        [labels[exercise.id], exercise["name"].text].compactMap { $0 }.joined(separator: " · ")
    }
}

extension RecordValue {
    var unit: String { self["progression"]["unit"].text ?? "" }
    var formatted: String { number?.formatted(.number.precision(.fractionLength(0...4))) ?? "–" }

    private var repsLabel: String {
        phoneMetric == .repsOnly && Equipment.perSide(of: self)["amount"] == true ? "reps / side" : "reps"
    }

    func duration(_ seconds: RecordValue) -> String {
        let side = Equipment.perSide(of: self)["amount"] == true ? " per side" : ""
        return "\(seconds.formatted) \(seconds.number == 1 ? "second" : "seconds")\(side)"
    }

    func summary(for exercise: RecordValue, type: String? = nil) -> String {
        if exercise.phoneMetric == .interval, let timer = IntervalTimer(exercise["timer"]) {
            return "Set \(self["setNumber"].formatted) · \(timer.describe(exercise["timer"]))"
        }
        let goal = Goals.effective(self)
        let manual = Goals.overridden(self) ? " · Manual" : ""
        if exercise.phoneMetric == .time {
            return "Set \(self["setNumber"].formatted) · \(exercise.duration(goal["time"]))\(manual)"
        }
        let reps = (goal["reps"].number == nil ? "?" : goal["reps"].formatted) + (type == "amrap" ? "+" : "")
        let values = exercise.phoneMetric == .weighted && goal["weight"].number != nil
            ? "\(goal["weight"].formatted) \(exercise.unit) × \(reps)" : "\(reps) \(exercise.repsLabel)"
        return "Set \(self["setNumber"].formatted) · \(values)\(manual)"
    }

    func plannedSummary(for exercise: RecordValue, in plans: [RecordValue]) -> String {
        let type = SetRules.plannedType(exercise, plan: self, plans: plans)
        return summary(for: exercise, type: type) + (type.map { " · " + SetChoice.named($0).title } ?? "")
    }

    var intervalResult: String {
        var parts = [String]()
        if has("actualRounds") { parts.append("\(self["actualRounds"].formatted) rounds") }
        if has("actualReps") { parts.append("\(self["actualReps"].formatted) reps") }
        if has("actualTime") { parts.append("\(self["actualTime"].formatted) seconds") }
        return parts.isEmpty ? "Done" : parts.joined(separator: " + ")
    }

    func actualSummary(for exercise: RecordValue) -> String {
        if exercise.phoneMetric == .interval { return intervalResult + " logged" }
        if exercise.phoneMetric == .time {
            return "\(exercise.duration(self["actualTime"])) logged"
        }
        let reps = self["actualReps"].formatted
        if exercise.phoneMetric == .weighted, self["actualWeight"].number != nil {
            return "\(self["actualWeight"].formatted) \(exercise.unit) × \(reps) logged"
        }
        return "\(reps) \(exercise.repsLabel) logged"
    }
}

struct WorkoutView: View {
    @Environment(TrainingModel.self) private var model
    let program: TrainingProgram
    let day: TrainingDay
    let session: WorkoutSession
    let target: WorkoutTarget
    @State private var discard: WorkoutTarget?
    @State private var finishEarly: WorkoutTarget?
    @State private var editedPlan: RecordKey?
    @State private var pendingDrop: (target: WorkoutTarget, exercise: RecordValue)?
    @State private var departure: (review: IntervalDeparture, title: String)?

    var body: some View {
        @Bindable var model = model
        List {
            Section {
                HStack {
                    Text("\(day.logs.count) of \(day.plans.count) sets logged").font(.headline)
                    Spacer()
                    Menu {
                        Button("Add exercise for today") { model.editor = .workoutExercise(target) }
                            .disabled(session.pausedAt != nil || !day.supportsPhoneLogging)
                        if day.supportsPhoneLogging, let next = day.next, let ex = day.exercises.first(where: { $0["id"] == next["exerciseId"] }) {
                            if ex.phoneMetric == .weighted {
                                Button("Edit bar and weight") { model.editor = .load(target, ex) }
                                    .disabled(session.pausedAt != nil)
                            }
                            Button("Bar and plates") { model.editor = .plates(ex.unit) }
                            Button("Workout note") {
                                model.editor = .workoutNote(target, ex, model.snapshot?.workoutNotes[ex.id] ?? "")
                            }
                            .disabled(session.pausedAt != nil)
                        }
                        if day.next != nil {
                            Button("Finish early") { finishEarly = target }
                                .disabled(model.blockingRepeatTap)
                        }
                        Button("Discard workout", role: .destructive) { discard = target }
                    } label: {
                        Label("Workout options", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                            .font(.title2).frame(minWidth: 44, minHeight: 44)
                    }
                }
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 12))
                if !day.plans.isEmpty {
                    ProgressView(value: Double(day.logs.count), total: Double(day.plans.count))
                }
                if day.logs.values.contains(where: { $0["type"] == "warmup" || $0["type"] == "drop" }) {
                    Text("Work sets · \(day.workCount)").foregroundStyle(.secondary)
                }
                WorkoutTiming(session: session)
                if day.supportsPhoneLogging, let sequence = session.undoSequence {
                    Button(session.undoingType ? "Undo type change" : "Undo last set", systemImage: "arrow.uturn.backward") {
                        model.save { tx, stamp in try tx.undoLastSet(sequence: sequence, stamp) }
                    }
                }
            } header: {
                let name = program.progress.days.first { $0.id == RecordKey(session.dayId) }?["name"].text ?? ""
                let title = program.program["name"].text ?? ""
                if program.program.id == SlotID.oneOffs {
                    Text("\(name) · Week \(session.week)").textCase(nil)
                } else {
                    Text("\(name) · \(title) · Week \(session.week)").textCase(nil)
                }
            }
            if !day.supportsPhoneLogging, day.next != nil {
                Section("Workout changed") {
                    Text("This day contains a set the phone cannot log. Finish early to keep logged sets and skip the rest, or discard this workout.")
                    Button("Finish early") { finishEarly = target }
                        .disabled(model.blockingRepeatTap)
                    Button("Discard workout", role: .destructive) { discard = target }
                }
            } else if let plan = day.next, let exercise = day.exercises.first(where: { $0["id"] == plan["exerciseId"] }) {
                let sets = day.plans.filter { $0["exerciseId"].key == exercise.id }
                let open = sets.filter { day.logs[$0.id] == nil }.count
                let last = exercise.phoneMetric == .weighted && Goals.effective(plan)["weight"].number == nil
                    ? program.lastWeight(for: exercise.id) : nil
                let plannedType = session.openingType(exercise, plan: plan, in: day)
                let previous = plannedType == "drop" ? day.previousWeight(for: plan) : nil
                if let plates = model.snapshot?.equipment.plates(for: exercise) {
                    let steps = program.warmup(for: exercise, in: day, using: plates)
                    if !steps.isEmpty {
                        WarmupRow(exercise: exercise, steps: steps, ticks: session.ticks(for: exercise.id), target: target)
                            .id(exercise.id).disabled(session.pausedAt != nil)
                    }
                }
                if exercise.phoneMetric == .interval, let timer = IntervalTimer(exercise["timer"]) {
                    IntervalEntry(title: day.title(exercise), exercise: exercise, plan: plan, target: target,
                                  timer: timer, draft: session.interval?.draft, countdown: model.snapshot?.countdown ?? 0)
                        .id([plan, exercise, .integer(session.startedAt), .integer(model.setEditorGeneration)])
                        .disabled(session.pausedAt != nil)
                } else {
                    SetEntry(title: day.title(exercise), plan: plan, exercise: exercise, target: target, open: open,
                             lastWeight: last, plannedType: plannedType, previous: previous, editedPlan: $editedPlan)
                        .id([plan, exercise, .integer(session.startedAt), .integer(model.setEditorGeneration),
                             .string(plannedType ?? ""), previous.map(RecordValue.numeric) ?? .null])
                }
                if exercise.has("swapOf") {
                    ReplacementControls(program: program, exercise: exercise, target: target,
                                        open: open, unlogged: open == sets.count)
                        .disabled(session.pausedAt != nil)
                }
                if let rest = session.rest { RestControls(rest: rest) }
            } else if day.plans.isEmpty {
                Button("Add exercise for today", systemImage: "plus") { model.editor = .workoutExercise(target) }
                    .disabled(session.pausedAt != nil)
            } else {
                Button("Finish workout") { model.save { tx, stamp in try tx.finishWorkout(stamp, target: target) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.blockingRepeatTap)
            }
            if day.supportsPhoneLogging, program.program.id == SlotID.oneOffs, day.exercises.count > 1 {
                Section("Supersets") {
                    ForEach(day.exercises.dropLast(), id: \.id) { exercise in
                        if let i = day.exercises.firstIndex(of: exercise) {
                            let next = day.exercises[i + 1]
                            let linked = Supersets.linked(exercise, next)
                            Button("\(linked ? "Unlink" : "Link") \(exercise["name"].text ?? "") and \(next["name"].text ?? "")") {
                                model.save { tx, stamp in
                                    try tx.linkOneOff(target, exercise: exercise.id, next: next.id, link: !linked, stamp)
                                }
                            }
                        }
                    }
                }.disabled(session.pausedAt != nil)
            }
            if day.supportsPhoneLogging, session.interval == nil {
                ForEach(day.exercises.filter { day.canAppendDrop(to: $0) }, id: \.id) { ex in
                    Button("Add drop set · \(day.title(ex))", systemImage: "plus") {
                        if let next = day.next, editedPlan == next.id ||
                            day.exercises.first(where: { $0["id"] == next["exerciseId"] })?.phoneMetric == .interval {
                            pendingDrop = (target, ex)
                        } else {
                            model.save { tx, stamp in try tx.appendDrop(target, exercise: ex, stamp) }
                        }
                    }
                    .accessibilityHint("Stops rest and adds one lighter set this week. Log it when ready.")
                    .disabled(session.pausedAt != nil || model.blockingRepeatTap)
                }
            }
            Section("Workout order") {
                ForEach(day.plans, id: \.id) { plan in
                    if let ex = day.exercises.first(where: { $0["id"] == plan["exerciseId"] }) {
                        VStack(alignment: .leading) {
                            let log = day.logs[plan.id]
                            let type = log == nil ? session.openingType(ex, plan: plan, in: day)
                                : SetRules.typeOf(ex, plan: plan, plans: day.plans, log: log)
                            Text("\(day.title(ex)) · Set \(plan["setNumber"].formatted)" +
                                 (type.map { " · " + SetChoice.named($0).title } ?? ""))
                            if let log = day.logs[plan.id] {
                                if log["done"] == false {
                                    Label("Skipped", systemImage: "forward.end")
                                } else if ex.phoneMetric == nil {
                                    Label("Logged", systemImage: "checkmark.circle.fill")
                                } else {
                                    HStack {
                                        Text(log.actualSummary(for: ex))
                                        Spacer()
                                        if ex.phoneMetric != .interval {
                                            Menu {
                                                TypeOptions(exercise: ex, type: type) { option in
                                                    model.save { tx, stamp in
                                                        try tx.changeSetType(target, plan: plan.id, to: option, stamp)
                                                    }
                                                }
                                            } label: {
                                                Label("Change type", systemImage: "pencil")
                                                    .labelStyle(.iconOnly).frame(width: 44, height: 44)
                                            }
                                            .buttonStyle(.borderless)
                                            .accessibilityLabel("Change type for \(day.title(ex)), set \(plan["setNumber"].formatted), \(SetChoice.named(type).title)")
                                            .disabled(session.pausedAt != nil)
                                        }
                                    }
                                    if let metric = ex.phoneMetric, metric != .interval, SetRules.judged(type) {
                                        let goal = Goals.effective(plan)
                                        let hit = Goals.status(metric: metric.rawValue, goal: goal, log: log) == "hit"
                                        let floor = type == "amrap" ? " · Goal \(goal["reps"].formatted)+" : ""
                                        Text((hit ? "Goal met" : "Below goal") + floor)
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            } else {
                                if day.supportsPhoneLogging, day.next?["exerciseId"] != ex["id"],
                                   day.plans.first(where: { $0["exerciseId"] == ex["id"] && day.logs[$0.id] == nil })?.id == plan.id,
                                   ex.id.string != nil {
                                    Button("Go to \(day.title(ex))") {
                                        if session.interval != nil {
                                            guard let snapshot = model.snapshot, snapshot.target == target,
                                                  let review = snapshot.intervalDeparture(to: ex.id) else { return }
                                            departure = (review, day.title(ex))
                                        } else {
                                            model.save(edit: .focus) { tx, _ in try tx.focusExercise(ex.id, target: target) }
                                        }
                                    }.disabled(session.pausedAt != nil)
                                } else {
                                    Text(plan.id == day.next?.id ? "Up next" : "Open").foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            ForEach(day.exercises.filter { $0.phoneMetric == .repsOnly || $0.phoneMetric == .time }, id: \.id) { ex in
                let next = program.progress.plans.filter {
                    $0["exerciseId"].key == ex.id && $0["week"].int == session.week + 1
                }.sorted { ($0["setNumber"].int ?? 0) < ($1["setNumber"].int ?? 0) }
                if !next.isEmpty {
                    Section(day.title(ex)) {
                        Text("Week \(session.week + 1) goals").font(.headline)
                        ForEach(next, id: \.id) { Text($0.plannedSummary(for: ex, in: next)) }
                    }
                }
            }
            ForEach(program.recommendations.filter { item in
                item["exercise"]["dayId"].key == RecordKey(session.dayId) && item["exercise"]["metric"] == "weight_reps"
            }, id: \.self) { item in
                let ex = item["exercise"], rec = item["rec"]
                Section(ex["name"].text ?? "") {
                    if let weight = rec["weight"].number {
                        Text("Suggested start · \(weight.formatted()) \(ex.unit)")
                        Text(rec["reason"].text ?? "").foregroundStyle(.secondary)
                    }
                    let next = program.progress.plans.filter {
                        $0["exerciseId"].key == ex.id && $0["week"].int == session.week + 1
                    }.sorted { ($0["setNumber"].int ?? 0) < ($1["setNumber"].int ?? 0) }
                    if !next.isEmpty {
                        Text("Week \(session.week + 1) goals").font(.headline)
                        ForEach(next, id: \.id) { Text($0.plannedSummary(for: ex, in: next)) }
                    }
                }
            }
        }
        .alert("Leave this set?", isPresented: Binding(
            get: { pendingDrop != nil }, set: { if !$0 { pendingDrop = nil } }
        ), presenting: pendingDrop) { reviewed in
            Button("Keep editing", role: .cancel) {}
            Button("Discard entry and add drop", role: .destructive) {
                model.save { tx, stamp in
                    try tx.appendDrop(reviewed.target, exercise: reviewed.exercise, stamp)
                }
            }
        } message: { _ in
            Text("Adding a drop set stops rest and leaves the current entry. Unsaved values and any running set timer will be lost.")
        }
        .alert("Discard interval result?", isPresented: Binding(
            get: { departure != nil }, set: { if !$0 { departure = nil } }
        ), presenting: departure) { choice in
            Button("Keep result", role: .cancel) {}
            Button("Discard and go", role: .destructive) {
                model.save(edit: .focus) { tx, _ in try tx.discardIntervalAndFocus(choice.review) }
            }
        } message: { choice in
            Text("Going to \(choice.title) discards this unlogged interval result. Keep it here to log the set first.")
        }
        .alert("Finish early?", isPresented: Binding(
            get: { finishEarly != nil }, set: { if !$0 { finishEarly = nil } }
        ), presenting: finishEarly) { confirmed in
            Button("Keep training", role: .cancel) {}
            Button("Finish and skip") {
                model.save(edit: .finish) { tx, stamp in
                    try tx.finishWorkout(stamp, target: confirmed, skippingOpen: true)
                }
            }
        } message: { _ in
            let open = day.plans.count - day.logs.count
            Text("Skip the remaining \(open) \(open == 1 ? "set" : "sets") and save this workout? Logged sets will stay.")
        }
        .alert("Discard this workout?", isPresented: Binding(
            get: { discard != nil }, set: { if !$0 { discard = nil } }
        ), presenting: discard) { confirmed in
            Button("Keep workout", role: .cancel) {}
            Button("Discard", role: .destructive) {
                model.save(edit: .discard) { tx, stamp in try tx.discardWorkout(confirmed, stamp) }
            }
        } message: { _ in
            if program.program.id == SlotID.oneOffs {
                Text("This one-off day, its exercises and sets will be removed.")
            } else {
                Text("Sets and notes added since you started will be removed, along with today’s new exercises and swaps. Earlier logs will stay.")
            }
        }
        .sheet(item: $model.correction) { request in
            NavigationStack { CorrectDurationView(request: request) }
                .interactiveDismissDisabled(model.saving)
        }
        .scrollDismissesKeyboard(.immediately)
        .toolbar { ToolbarItem(placement: .keyboard) { DismissKeyboard() } }
    }
}

private struct ReplacementControls: View {
    @Environment(TrainingModel.self) private var model
    let program: TrainingProgram
    let exercise: RecordValue
    let target: WorkoutTarget
    let open: Int
    let unlogged: Bool

    var body: some View {
        let siblings = program.progress.exercises.filter { $0["dayId"] == exercise["dayId"] }
        HStack {
            if let planned = siblings.first(where: { $0["id"] == exercise["swapOf"] }) {
                Text("For \(planned["name"].text ?? "") · \(open) open").font(.subheadline)
            }
            if unlogged, let giver = Swaps.giver(of: exercise, in: siblings) {
                Spacer()
                Button("Give back") {
                    model.save { tx, stamp in try tx.unswap(target, replacement: exercise.id, stamp) }
                }
                .buttonStyle(.borderless)
                .accessibilityHint("Return open sets to \(giver["name"].text ?? "")")
            }
        }
    }
}

private struct WorkoutTiming: View {
    @Environment(TrainingModel.self) private var model
    @Environment(\.scenePhase) private var phase
    let session: WorkoutSession

    var body: some View {
        let paused = session.pausedAt != nil
        HStack {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                let now = session.pausedAt ?? TrainingModel.now
                let elapsed = clock(session.stopwatch.activeMs(at: now) / 1000)
                VStack(alignment: .leading) {
                    Text(paused ? "Paused at \(elapsed)" : "Active \(elapsed)")
                    if let rest = session.rest {
                        let left = (rest.remainingMs(at: now) + 999) / 1000
                        let complete = rest.isExpired || model.alerts.observed == rest
                        Text(complete || left == 0 ? "Rest complete" : "Rest \(clock(left))").bold()
                            .onChange(of: left == 0, initial: true) {
                                if !paused, left == 0 { model.alerts.tick(rest, at: now) }
                            }
                    } else {
                        Text("No rest").foregroundStyle(.secondary)
                    }
                }
                .monospacedDigit()
            }
            .id(phase)
            Spacer()
            Button(paused ? "Resume workout" : "Pause workout") {
                model.save(change: paused ? .resume : .pause) { tx, stamp in
                    if paused { try tx.resumeWorkout(stamp) }
                    else { try tx.pauseWorkout(stamp) }
                }
            }
            .buttonStyle(.bordered)
        }
    }

    private func clock(_ seconds: Int64) -> String {
        String(format: "%lld:%02lld", seconds / 60, seconds % 60)
    }
}

private struct RestControls: View {
    @Environment(TrainingModel.self) private var model
    let rest: WorkoutRest

    var body: some View {
        Section {
            Text(rest.label).font(.headline)
            Button("Dismiss rest") {
                let sequence = rest.sequence
                model.save { tx, _ in try tx.cancelRest(sequence: sequence) }
            }
            switch model.alerts.state {
            case .available:
                Button("Enable rest alerts") { Task { await model.alerts.enable() } }
            case .enabled:
                Label("Rest alerts enabled", systemImage: "bell")
            case .denied:
                Text("Rest alerts are off in Settings. The timer still works here.")
            case .failed:
                Button("Retry rest alerts") { Task { await model.alerts.enable() } }
            }
        } header: {
            Text("Rest")
        }
    }
}

private struct TypeOptions: View {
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

private struct SetEntry: View {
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

private struct CorrectDurationView: View {
    @Environment(TrainingModel.self) private var model
    let request: DurationCorrection
    @State private var minutes = ""

    private var activeMs: Int64? {
        guard let value = Int64(minutes.trimmed), (0...WorkoutTimes.maxActive / 60_000).contains(value) else {
            return nil
        }
        return value * 60_000
    }

    var body: some View {
        Form {
            Section {
                if request.rewoundDuringPause {
                    Text("The clock moved back during your pause. Enter your training time to use the finish tap as the end.")
                } else if request.needsNewStart {
                    Text("The clock moved back before this workout started. Enter your training time to correct the start.")
                } else {
                    Text("The timer ran for more than seven days. Enter the time you spent training to finish this workout.")
                }
                TextField("Active minutes", text: $minutes).keyboardType(.numberPad)
            } footer: {
                if request.needsNewStart {
                    Text("Enter 0 to 10,080 whole minutes. The workout will start that many minutes before you tapped Finish. Logged sets will stay unchanged.")
                } else {
                    Text("Enter 0 to 10,080 whole minutes. Your start and finish times and logged sets will stay the same.")
                }
            }
            Button("Save and finish") {
                guard let activeMs else { return }
                let correction = request
                model.save { tx, stamp in
                    try tx.finishWorkout(stamp, correcting: correction, activeMs: activeMs)
                }
            }
            .disabled(activeMs == nil)
        }
        .disabled(model.saving)
        .navigationTitle("Correct active time")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { model.correction = nil }.disabled(model.saving)
            }
            ToolbarItem(placement: .keyboard) { DismissKeyboard() }
        }
        .modifier(SaveFailureAlert(inEditor: true))
    }
}
