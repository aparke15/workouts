import SwiftUI
import WorkoutDomain
import WorkoutStore

struct WorkoutView: View {
    @Environment(TrainingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    let program: TrainingProgram
    let day: TrainingDay
    let session: WorkoutSession
    let target: WorkoutTarget
    let checkingLaunch: Bool
    @Environment(\.dynamicTypeSize) private var size
    @State private var timingHeight: CGFloat = 0
    @State private var showNotes = false
    @State private var showOrder = false
    @State private var showGoals = false
    @State private var showHistory = false
    @State private var discard: WorkoutTarget?
    @State private var finishEarly: WorkoutTarget?
    @State private var setDrafts = DraftKeeper<SetDraft>()
    @State private var intervalDrafts = DraftKeeper<IntervalResultDraft>()
    @State private var logOverflows = false
    @State private var logBottom: CGFloat?
    @State private var logRow = ViewMarker()
    @State private var editing: CGFloat?
    @State private var pendingDrop: (target: WorkoutTarget, exercise: RecordValue)?
    @State private var departure: (review: IntervalDeparture, title: String)?

    var body: some View {
        @Bindable var model = model
        let oneOffLinks = day.supportsPhoneLogging && program.program.id == SlotID.oneOffs && day.exercises.count > 1
        let dropOptions = day.supportsPhoneLogging && session.interval == nil
            ? day.exercises.filter { day.canAppendDrop(to: $0) } : []
        let nextPlan = day.next
        let nextExercise = nextPlan.flatMap { plan in day.exercises.first { $0["id"] == plan["exerciseId"] } }
        // Keep adjacent actions in the entry row. List otherwise recycles the
        // focused disclosure while Dynamic Type grows the inputs above it.
        let adjacent = day.supportsPhoneLogging && nextExercise?.phoneMetric != .interval
            && nextExercise?.has("swapOf") == false && session.rest == nil && !oneOffLinks && dropOptions.isEmpty
        let entry = nextEntry(nextPlan, nextExercise)
        let logPinned = entry != nil && (size.isAccessibilitySize || logOverflows || editing != nil)
        List {
            Group {
            sessionHeader
                .padding(.bottom, 8)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                .listRowSeparator(.hidden)
            if let dayNotes {
                notesButton(dayNotes)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 8, trailing: 0))
                    .listRowSeparator(.hidden)
            }
            if !day.supportsPhoneLogging, nextPlan != nil {
                ThemedSection("Workout changed") {
                    Text("This day contains a set the phone cannot log. Finish early to keep logged sets and skip the rest, or discard this workout.")
                    Button("Finish early") { finishEarly = target }
                        .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                        .disabled(model.blockingRepeatTap)
                    Button("Discard workout", role: .destructive) { discard = target }
                        .buttonStyle(WorkoutButtonStyle(variant: .danger))
                }
            } else if let plan = nextPlan, let exercise = nextExercise {
                let sets = day.plans.filter { $0["exerciseId"].key == exercise.id }
                let open = sets.filter { day.logs[$0.id] == nil }.count
                if let plates = model.snapshot?.equipment.plates(for: exercise) {
                    let steps = program.warmup(for: exercise, in: day, using: plates)
                    if !steps.isEmpty {
                        WarmupRow(exercise: exercise, steps: steps, ticks: session.ticks(for: exercise.id), target: target)
                            .id(exercise.id).disabled(session.pausedAt != nil)
                    }
                }
                switch entry {
                case .interval(let log, let key):
                    IntervalEntry(title: day.title(exercise), log: log, countdown: model.snapshot?.countdown ?? 0,
                                  logPinned: logPinned, logRow: logRow) { logBottom = $0 }
                        .id(key)
                        .disabled(session.pausedAt != nil)
                case .set(let log, let key):
                    SetEntry(title: day.title(exercise), log: log, open: open, logPinned: logPinned, logRow: logRow) {
                        logBottom = $0
                    } details: {
                        if adjacent { detailActions }
                    }
                    .id(key)
                case nil: EmptyView()
                }
                if exercise.has("swapOf") {
                    ReplacementControls(program: program, exercise: exercise, target: target,
                                        open: open, unlogged: open == sets.count)
                        .disabled(session.pausedAt != nil)
                }
                WorkoutNoteReply(exercise: exercise.id, name: day.title(exercise), week: session.week)
                if let rest = session.rest { RestControls(rest: rest, paused: session.pausedAt != nil) }
            } else if day.plans.isEmpty {
                Button("Add exercise for today", systemImage: "plus") { model.editor = .workoutExercise(target) }
                    .buttonStyle(WorkoutButtonStyle(variant: .secondary))
                    .disabled(session.pausedAt != nil)
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            } else {
                Button("Finish workout") { model.save { tx, stamp in try tx.finishWorkout(stamp, target: target) } }
                    .buttonStyle(WorkoutButtonStyle(variant: .primary))
                    .disabled(model.blockingRepeatTap)
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            if oneOffLinks {
                ThemedSection("Supersets") {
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
            ForEach(dropOptions, id: \.id) { ex in
                Button("Add drop set · \(day.title(ex))", systemImage: "plus") {
                    if entry?.leavesWork == true {
                        pendingDrop = (target, ex)
                    } else {
                        model.save { tx, stamp in try tx.appendDrop(target, exercise: ex, stamp) }
                    }
                }
                .accessibilityHint("Stops rest and adds one lighter set this week. Log it when ready.")
                .disabled(session.pausedAt != nil || model.blockingRepeatTap)
            }
            if !adjacent {
                detailActions.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            if showOrder {
                Section { orderRows }
                if hasGoals { Section { goalButton } }
            }
            if hasGoals, showGoals { goalRows }
            }
            .listRowBackground(theme.panel).listRowSeparatorTint(theme.line)
        }
        .contentMargins(.top, 4, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(theme.base)
        .overlay(alignment: .bottom) { WorkoutRecordNotice() }
        .modifier(PinnedRest(session: session, headerHeight: timingHeight))
        .modifier(PinnedLog(rowBottom: entry == nil ? nil : logBottom, overflows: $logOverflows,
                            pinned: logPinned, editing: editing) {
            Group {
                switch entry {
                case .set(let log, _): LogSetButton(log: log)
                case .interval(let log, _): LogIntervalButton(log: log, expand: true)
                case nil: EmptyView()
                }
            }
            .disabled(session.pausedAt != nil || model.blockingRepeatTap)
        })
        .sheet(isPresented: $showHistory) {
            if let nextExercise { CurrentExerciseHistory(exercise: nextExercise).workoutSheet() }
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
                // Offers Undo, which reopens this workout (WorkoutCorrections.swift).
                model.correct(.finishEarly(confirmed))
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
                model.correct(.discardWorkout(confirmed))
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
        .keyboardDone(above: logRow, editing: $editing)
    }

    private enum Entry {
        case set(SetLog, key: [RecordValue])
        case interval(IntervalLog, key: [RecordValue])

        /// Whether moving to another set would lose something typed or timed.
        @MainActor var leavesWork: Bool {
            switch self {
            case .set(let log, _): log.draft.edited
            case .interval: true
            }
        }
    }

    /// The set to log next, with the draft that belongs to it.
    private func nextEntry(_ plan: RecordValue?, _ exercise: RecordValue?) -> Entry? {
        guard day.supportsPhoneLogging, let plan, let exercise else {
            setDrafts.clear()
            intervalDrafts.clear()
            return nil
        }
        let key = [plan, exercise, .integer(session.startedAt), .integer(model.setEditorGeneration)]
        if exercise.phoneMetric == .interval, let timer = IntervalTimer(exercise["timer"]) {
            setDrafts.clear()
            return .interval(IntervalLog(plan: plan, exercise: exercise, target: target, timer: timer,
                                         saved: session.interval?.draft,
                                         draft: intervalDrafts.draft(for: key) { IntervalResultDraft() }), key: key)
        }
        intervalDrafts.clear()
        let last = exercise.phoneMetric == .weighted && Goals.effective(plan)["weight"].number == nil
            ? program.lastWeight(for: exercise.id) : nil
        let plannedType = session.openingType(exercise, plan: plan, in: day)
        let previous = plannedType == "drop" ? day.previousWeight(for: plan) : nil
        let setKey = key + [.string(plannedType ?? ""), previous.map(RecordValue.numeric) ?? .null]
        return .set(SetLog(plan: plan, exercise: exercise, target: target, lastWeight: last,
                           plannedType: plannedType, previous: previous,
                           draft: setDrafts.draft(for: setKey) { SetDraft() }), key: setKey)
    }

    /// How to run the day, such as a circuit or when to end a set. A one-off
    /// from a template keeps the template's guidance here.
    private var dayNotes: String? {
        let day = program.progress.days.first { $0.id == RecordKey(session.dayId) }
        guard let notes = day?["notes"].text?.trimmed, !notes.isEmpty else { return nil }
        return notes
    }

    /// Two lines until tapped, so long notes don't push the set off screen.
    private func notesButton(_ notes: String) -> some View {
        Button { showNotes.toggle() } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(notes)
                    .lineLimit(showNotes ? nil : 2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: showNotes ? "chevron.up" : "chevron.down").accessibilityHidden(true)
            }
            .font(.subheadline)
            .foregroundStyle(theme.dim)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 44)
            .background(theme.panel, in: .rect(cornerRadius: 16))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Day notes: \(notes)")
        .accessibilityValue(showNotes ? "Expanded" : "Collapsed")
        .accessibilityIdentifier("workout.dayNotes")
    }

    private var detailActions: some View {
        VStack(spacing: 0) {
            Button { showOrder.toggle() } label: {
                detailLabel("Workout order", icon: "list.number", expanded: showOrder)
            }
            .accessibilityIdentifier("workout.order")
            .accessibilityValue(showOrder ? "Expanded" : "Collapsed")
            if !showOrder, hasGoals {
                Divider()
                goalButton
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(theme.panel, in: .rect(cornerRadius: 16))
        .padding(.vertical, 12)
    }

    private var goalButton: some View {
        Button { showGoals.toggle() } label: {
            detailLabel("Goals and recommendations", icon: "target", expanded: showGoals)
        }
        .accessibilityIdentifier("workout.goals")
        .accessibilityValue(showGoals ? "Expanded" : "Collapsed")
        .buttonStyle(.plain)
    }

    private func detailLabel(_ title: String, icon: String, expanded: Bool) -> some View {
        HStack {
            Image(systemName: icon).accessibilityHidden(true)
            Text(title).font(.headline)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                .foregroundStyle(theme.dim).accessibilityHidden(true)
        }
        .padding(.vertical, 12)
        .frame(minHeight: 44).contentShape(Rectangle())
    }

    private var sessionHeader: some View {
        let name = program.progress.days.first { $0.id == RecordKey(session.dayId) }?["name"].text ?? ""
        let title = program.program["name"].text ?? ""
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 8))
        return VStack(alignment: .leading, spacing: 6) {
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(name.isEmpty ? "Workout" : name).font(.title3.bold())
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                            .accessibilityIdentifier("home.title")
                            .accessibilityValue(checkingLaunch ? "Network guard active" : "")
                        options
                        if model.saving { ProgressView() }
                    }
                    if program.program.id != SlotID.oneOffs {
                        Text("\(title) · Week \(session.week)")
                            .font(.caption).foregroundStyle(theme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                WorkoutTiming(session: session).layoutPriority(1)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { timingHeight = $0 }
            HStack {
                Text("\(day.logs.count) of \(day.plans.count) sets logged")
                    .font(.subheadline).foregroundStyle(theme.dim)
                Spacer()
                if day.supportsPhoneLogging, let sequence = session.undoSequence {
                    Button(session.undoingType ? "Undo type change" : "Undo last set", systemImage: "arrow.uturn.backward") {
                        model.save { tx, stamp in try tx.undoLastSet(sequence: sequence, stamp) }
                    }
                    .buttonStyle(.plain)
                    .font(.subheadline.bold())
                    .frame(minHeight: 44)
                }
            }.frame(minHeight: 44)
            if day.logs.values.contains(where: { $0["type"] == "warmup" || $0["type"] == "drop" }) {
                Text("Work sets · \(day.workCount)").font(.caption).foregroundStyle(theme.dim)
            }
            if !day.plans.isEmpty {
                ProgressView(value: Double(day.logs.count), total: Double(day.plans.count))
                    .tint(theme.hit).accessibilityHidden(true)
            }
        }
    }

    private var options: some View {
        Menu {
            Button("Add exercise for today") { model.editor = .workoutExercise(target) }
                .disabled(session.pausedAt != nil || !day.supportsPhoneLogging)
            if day.supportsPhoneLogging, let next = day.next, let ex = day.exercises.first(where: { $0["id"] == next["exerciseId"] }) {
                if ex.phoneMetric == .weighted, model.canEditPrograms || program.program.id == SlotID.oneOffs {
                    Button("Edit bar and weight") { model.editor = .load(target, ex) }
                        .disabled(session.pausedAt != nil)
                }
                Button("Bar and plates") { model.editor = .plates(ex.unit) }
                Button("Exercise history") { showHistory = true }
                    .accessibilityIdentifier("workout.history")
                if model.canWriteNotes {
                    Button("Workout note") {
                        model.editor = .workoutNote(target, ex, model.snapshot?.workoutNotes[ex.id] ?? "")
                    }
                    .disabled(session.pausedAt != nil)
                }
                if session.interval == nil {
                    Button("Add set · \(day.title(ex))") { model.correct(.addWorkoutSet(target, exercise: ex)) }
                        .disabled(session.pausedAt != nil || ex.setCount(week: session.week) >= Limits.sets)
                }
                if model.canEditPrograms, session.interval == nil, !ex.has("swapOf"), program.program.id != SlotID.oneOffs {
                    Button("Replace \(day.title(ex)) permanently") {
                        model.editor = .correction(.replaceInWorkout(target, program, ex))
                    }
                    .disabled(session.pausedAt != nil)
                }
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
        .buttonStyle(.plain)
        // On iOS 18 the menu forgets its icon's name when this row has been far
        // off the screen.
        .accessibilityLabel("Workout options")
    }

    @ViewBuilder private var orderRows: some View {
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
                            HStack {
                                Label("Skipped", systemImage: "forward.end")
                                Spacer()
                                correctButton(ex, plan: plan, log: log, type: type)
                            }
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
                                correctButton(ex, plan: plan, log: log, type: type)
                            }
                            if let metric = ex.phoneMetric, metric != .interval, SetRules.judged(type) {
                                let goal = Goals.effective(plan)
                                let hit = Goals.status(metric: metric.rawValue, goal: goal, log: log) == "hit"
                                let floor = type == "amrap" ? " · Goal \(goal["reps"].formatted)+" : ""
                                Text((hit ? "Goal met" : "Below goal") + floor)
                                    .font(.caption).foregroundStyle(.themeDim)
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
                            Text(plan.id == day.next?.id ? "Up next" : "Open").foregroundStyle(theme.dim)
                        }
                    }
                }
            }
        }
    }

    /// Edit or clear a logged or skipped set of this workout.
    @ViewBuilder private func correctButton(_ ex: RecordValue, plan: RecordValue, log: RecordValue,
                                            type: String?) -> some View {
        if day.supportsPhoneLogging, ex.phoneMetric != nil, session.interval == nil {
            Button {
                model.editor = .correction(.workoutSet(target, plan: plan, exercise: ex, log: log, type: type))
            } label: {
                Label("Correct set", systemImage: "square.and.pencil")
                    .labelStyle(.iconOnly).frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Correct \(day.title(ex)), set \(plan["setNumber"].formatted)")
            .accessibilityIdentifier("workout.correct.\(plan.id.string ?? "")")
            .disabled(session.pausedAt != nil)
        }
    }

    private var hasGoals: Bool {
        let ids = Set(day.exercises.filter { $0.phoneMetric == .repsOnly || $0.phoneMetric == .time }.map(\.id))
        return program.progress.plans.contains {
            $0["week"].int == session.week + 1 && ($0["exerciseId"].key.map(ids.contains) ?? false)
        } || program.recommendations.contains {
            $0["exercise"]["dayId"].key == RecordKey(session.dayId) && $0["exercise"]["metric"] == "weight_reps"
        }
    }

    @ViewBuilder private var goalRows: some View {
        ForEach(day.exercises.filter { $0.phoneMetric == .repsOnly || $0.phoneMetric == .time }, id: \.id) { ex in
            let next = program.progress.plans.filter {
                $0["exerciseId"].key == ex.id && $0["week"].int == session.week + 1
            }.sorted { ($0["setNumber"].int ?? 0) < ($1["setNumber"].int ?? 0) }
            if !next.isEmpty {
                ThemedSection(day.title(ex)) {
                    Text("Week \(session.week + 1) goals").font(.headline)
                    ForEach(next, id: \.id) { Text($0.plannedSummary(for: ex, in: next)) }
                }
            }
        }
        ForEach(program.recommendations.filter { item in
            item["exercise"]["dayId"].key == RecordKey(session.dayId) && item["exercise"]["metric"] == "weight_reps"
        }, id: \.self) { item in
            let ex = item["exercise"], rec = item["rec"]
            ThemedSection(ex["name"].text ?? "") {
                if let weight = rec["weight"].number {
                    Text("Suggested start · \(weight.formatted()) \(ex.unit)")
                    Text(rec["reason"].text ?? "").foregroundStyle(.themeDim)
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
