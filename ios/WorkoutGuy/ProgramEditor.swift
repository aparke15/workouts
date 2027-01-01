import SwiftUI
import WorkoutDomain
import WorkoutStore

enum Editor: Identifiable {
    case programs(ProgramLineup)
    /// A finished program from the Workout tab, at what comes next or its results.
    case finished(ProgramEntry, ProgramLineup, startNext: Bool)
    case editProgram(RecordKey, ProgramLineup, repeatCycle: Bool = false)
    case renameDraft(RecordValue, ProgramLineup)
    case plates(String?)
    case load(WorkoutTarget, RecordValue)
    case day(RecordKey)
    case oneOff
    case swap(WorkoutTarget, RecordValue, Int)
    case workoutExercise(WorkoutTarget)
    case workoutNote(WorkoutTarget, RecordValue, String)
    case exercise(RecordKey, RecordKey)
    /// The same form, filled in with an exercise already in the program.
    case editExercise(RecordKey, RecordValue)
    case goal(RecordKey, RecordValue, [RecordValue], [RecordValue])
    case correction(CorrectionRoute)

    var programID: RecordKey? {
        switch self {
        case .day(let id), .exercise(let id, _), .editExercise(let id, _), .goal(let id, _, _, _), .editProgram(let id, _, _): id
        default: nil
        }
    }
    var id: String {
        switch self {
        case .programs: "programs"
        case .finished: "finished"
        case .editProgram: "editProgram"
        case .renameDraft: "renameDraft"
        case .plates: "plates"
        case .load: "load"
        case .day: "day"
        case .oneOff: "oneOff"
        case .swap: "swap"
        case .workoutExercise: "workoutExercise"
        case .workoutNote: "workoutNote"
        case .exercise: "exercise"
        case .editExercise: "editExercise"
        case .goal: "goal"
        case .correction: "correction"
        }
    }
}

struct ProgramEditor: View {
    @Environment(TrainingModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let program: RecordKey
    let editor: Editor
    /// Set in Edit program, where an edited exercise waits for that screen's Save.
    let stage: ((RecordValue) -> Void)?
    @State private var name = ""
    @State private var sets = 3
    @State private var rest = "90"
    @State private var note = ""
    @State private var metric = PhoneMetric.weighted
    @State private var interval = IntervalDraft()
    /// What was chosen. Until then, the sides are a guess from the name.
    @State private var sides: RecordValue?
    @State private var lastSet = ""
    @State private var range = "8-12"
    @State private var weight = ""
    // Pounds until a unit is chosen (web blankExercise).
    @State private var unit = "lb"
    @State private var increment = "5"
    /// New exercises start in the account's unit once one was chosen (web ExerciseForm).
    @State private var seededUnit = false
    @State private var bar: String?
    @State private var progression = "double_progression"
    @State private var reps = ""
    @State private var future = false
    @State private var index = 0
    @State private var showCues = false
    @State private var pastNames: [RepsHistory] = []
    @State private var earlier: EarlierNote?
    @State private var choice = ShareChoice()
    private var library: ExerciseLibrary { model.library }

    /// Web `useCanShare`: signed in, and a name the library doesn't have. Only
    /// a new exercise is offered, never one being edited.
    private var canShare: Bool {
        !editing && model.accountScope != nil && metric != .interval && SharedLibrary.isValidName(name) && library.find(name) == nil
    }

    /// What the exercise being typed starts with, by how it's logged and whether it's a jump.
    private var start: ExerciseStart {
        ExerciseStart(metric: metric, plyometric: library.find(name)?.plyometric)
    }

    init(program: RecordKey, editor: Editor, stage: ((RecordValue) -> Void)? = nil) {
        self.program = program
        self.editor = editor
        self.stage = stage
        guard case .editExercise(_, let exercise) = editor, let metric = exercise.phoneMetric else { return }
        // Filled in before the form appears, so nothing here counts as a change to follow.
        _name = State(initialValue: exercise["name"].text ?? "")
        _metric = State(initialValue: metric)
        _range = State(initialValue: exercise["repRange"].text ?? "")
        _sets = State(initialValue: exercise["defaultSets"].int ?? 3)
        _weight = State(initialValue: exercise["startWeight"].entryText)
        _rest = State(initialValue: exercise["restSeconds"].entryText)
        _note = State(initialValue: exercise["notes"].text ?? "")
        _lastSet = State(initialValue: SetRules.lastSetFor(metric.rawValue, exercise["lastSet"].text) ?? "")
        _sides = State(initialValue: exercise["perSide"] == .null ? nil : exercise["perSide"])
        _bar = State(initialValue: exercise["bar"].text)
        if metric == .interval { _interval = State(initialValue: IntervalDraft(exercise["timer"])) }
        let progression = exercise["progression"]
        _unit = State(initialValue: exercise.unit)
        _increment = State(initialValue: progression["increment"].entryText)
        _progression = State(initialValue: progression["type"].text ?? "none")
        _seededUnit = State(initialValue: true)
    }

    private var editing: Bool {
        if case .editExercise = editor { return true }
        return false
    }

    private func side(_ key: String) -> Binding<Bool> {
        let current = sides ?? Equipment.guessPerSide(name: name, metric: metric.rawValue)
        return Binding(get: { current[key] == true }, set: { on in
            var fields = current.fields ?? [:]
            fields[RecordKey(key)] = .bool(on)
            sides = .object(fields)
        })
    }

    /// Web `pickMetric`. The range, rest and progression follow, as when they are changed by hand.
    private func pick(_ picked: String, metric logged: String) {
        name = picked
        if let logged = PhoneMetric(rawValue: logged), logged != .interval { metric = logged }
    }

    private func seedUnit() {
        guard !seededUnit else { return }
        seededUnit = true
        guard let chosen = model.snapshot?.equipment.explicitUnit, chosen != unit else { return }
        unit = chosen
        increment = chosen == "kg" ? "2.5" : "5"
    }

    var body: some View {
        if case let .editProgram(id, lineup, repeatCycle) = editor {
            ProgramEditingView(id: id, lineup: lineup, repeatCycle: repeatCycle)
        } else if case .correction(let route) = editor {
            CorrectionEditor(route: route)
                .disabled(model.saving)
                .scrollDismissesKeyboard(.immediately)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", systemImage: "xmark") { model.editor = nil }
                            .labelStyle(.iconOnly).disabled(model.saving)
                    }
                }
                .keyboardDone()
        } else if editing {
            // The other forms have no title. Even an empty one moves them down on iOS 26,
            // and the starting weight ends up behind the keyboard's bar.
            form.navigationTitle("Edit exercise").navigationBarTitleDisplayMode(.inline)
        } else {
            form
        }
    }

    private var form: some View {
        ThemedForm {
            switch editor {
            case .editProgram, .correction:
                EmptyView()
            case .plates(let unit):
                if let settings = model.snapshot?.equipment { PlatesEditor(source: settings, unit: unit) }
            case .load(let target, let exercise):
                ExerciseLoadEditor(target: target, exercise: exercise)
            case .renameDraft(let row, let review):
                TextField("Program name", text: $name).editsOnTap().onAppear { name = row["name"].text ?? "" }
                Button("Save name") {
                    let title = name
                    model.save { tx, stamp in try tx.renameDraft(row.id, to: title, reviewing: review, stamp) }
                }.disabled(!name.validName)
            case .programs(let lineup):
                ProgramLineupView(lineup: lineup)
            case .finished(let entry, let lineup, let startNext):
                ProgramLineupView(lineup: lineup, finished: entry, startNext: startNext)
            case .day:
                TextField("Day name", text: $name).editsOnTap()
                Button("Save day") {
                    let title = name.trimmed, id = program
                    model.save { tx, stamp in try tx.addDay(program: id, name: title, stamp) }
                }.disabled(!name.validName)
            case .oneOff:
                ThemedSection("One-off workout") {
                    TextField("Workout name (optional)", text: $name).editsOnTap()
                    Button("Start blank workout") { startOneOff() }
                        .disabled(name.trimmed.utf16.count > Limits.name)
                }
                if let lineup = model.snapshot?.lineup {
                    TemplateBrowserButton(lineup: lineup, oneOff: true)
                }
                if let past = model.snapshot?.pastOneOffs, !past.isEmpty {
                    ThemedSection("Start like an earlier workout") {
                        ForEach(past, id: \.self) { item in
                            Button {
                                startOneOff(from: item["dayId"].key)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(item["name"].text ?? "")
                                    Text(item["exercises"].elements?.compactMap(\.text).joined(separator: ", ") ?? "")
                                        .font(.subheadline).foregroundStyle(.themeDim)
                                }
                            }
                            .disabled(name.trimmed.utf16.count > Limits.name)
                        }
                    }
                }
            case .workoutNote(let target, let exercise, let current):
                ThemedSection(exercise["name"].text ?? "") {
                    TextField("Workout note", text: $note, axis: .vertical)
                        .lineLimit(3...8).editsOnTap()
                        .onChange(of: exercise.id, initial: true) { note = current }
                        .task(id: exercise.id) {
                            guard let week = model.snapshot?.session?.week else { return }
                            earlier = await model.earlierNote(exercise: exercise.id, week: week)
                        }
                    if let earlier {
                        // Web notes.earlierNote: the last time, even from another program.
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Last note · Week \(earlier.week)" + (earlier.programName.map { " · \($0)" } ?? ""))
                                .font(.subheadline.bold())
                            Text(earlier.text).font(.subheadline).foregroundStyle(.themeDim)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("note.earlier")
                    }
                    Button("Save note") {
                        let text = note.trimmed
                        model.save { tx, stamp in
                            try tx.setWorkoutNote(target, exercise: exercise.id, text: text, stamp)
                        }
                    }
                    .disabled(note.trimmed.utf16.count > Limits.exerciseNote || note.trimmed == current)
                }
            case .swap(let target, let exercise, let count):
                SwapCard(target: target, exercise: exercise, count: count)
                    .padding(.bottom, 12)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
            case .exercise, .editExercise, .workoutExercise:
                let done = DoneBefore.names(pastNames, typed: name, metric: metric.rawValue)
                // However each is logged, as on web. Picking one sets the metric.
                let match = library.match(name).without(done.map(\.name))
                Picker("Metric", selection: $metric) {
                    Text("Weight and reps").tag(PhoneMetric.weighted)
                    Text("Reps only").tag(PhoneMetric.repsOnly)
                    Text("Time").tag(PhoneMetric.time)
                    Text("Timer").tag(PhoneMetric.interval)
                }
                .onAppear(perform: seedUnit)
                .pickerStyle(.segmented)
                .onChange(of: metric) {
                    if metric == .interval { sets = 1 }
                    range = editing ? ExerciseStart(metric: metric).range : start.range
                    lastSet = SetRules.lastSetFor(metric.rawValue, lastSet) ?? ""
                }
                // Anything already changed by hand stays (web library.ts `restart`).
                // An exercise being edited keeps its own.
                .onChange(of: start) { was, now in
                    if editing { return }
                    if range == was.range { range = now.range }
                    if rest == was.rest { rest = now.rest }
                    if progression == was.progression { progression = now.progression }
                }
                TextField("Exercise name", text: $name).autocorrectionDisabled().editsOnTap()
                    .loadingHistories($pastNames)
                DoneBeforeNames(name: name, metric: metric.rawValue, histories: pastNames) { history in
                    pick(history.name, metric: history.metric)
                }
                LibraryHelp(match: match, metric: metric.rawValue, showCues: $showCues) { pick($0.name, metric: $0.metric) }
                if metric == .interval { IntervalEditor(draft: $interval) }
                if metric == .weighted {
                    LabeledContent("Starting weight") {
                        TextField("Starting weight", text: $weight, prompt: Text("Optional"))
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }.editsOnTap()
                    HistoryFills(exercise: ["name": .string(name), "metric": .string(metric.rawValue),
                                            "progression": ["unit": .string(unit)]], histories: pastNames) { load, _ in
                        weight = RecordValue.numeric(load).entryText
                    }
                    Toggle("Weight per side", isOn: side("weight"))
                }
                if metric != .interval {
                    Toggle(metric == .time ? "Seconds per side" : "Reps per side", isOn: side("amount"))
                }
                Stepper("\(sets) sets", value: $sets, in: (editing ? 0 : 1)...Limits.sets)
                    .accessibilityIdentifier("exercise.sets")
                if metric != .interval {
                    let rangeLabel = metric == .time ? "Time range" : "Rep range"
                    LabeledContent(rangeLabel) { TextField(rangeLabel, text: $range).multilineTextAlignment(.trailing) }
                        .editsOnTap()
                }
                if metric == .time && !validRange {
                    Text("Use seconds or minutes, like 30s-45s or 1m.").font(.footnote)
                }
                LabeledContent("Rest (seconds)") {
                    TextField("0–3600", text: $rest).keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing).accessibilityIdentifier("exercise.rest")
                }.editsOnTap()
                if metric == .weighted {
                    Picker("Unit", selection: $unit) {
                        Text("kg").tag("kg")
                        Text("lb").tag("lb")
                    }.pickerStyle(.segmented)
                    BarPicker(name: name, bar: $bar)
                    Picker("Progression", selection: $progression) {
                        Text("None").tag("none")
                        Text("Double progression").tag("double_progression")
                        Text("Fixed increment").tag("fixed_increment")
                    }
                    if progression != "none" {
                        LabeledContent("Increment") {
                            TextField("Increment", text: $increment).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                                .accessibilityIdentifier("exercise.increment")
                        }.editsOnTap()
                    }
                }
                if metric != .interval {
                    Picker("Last set", selection: $lastSet) {
                        Text("Normal").tag("")
                        ForEach(SetRules.allowedLastSet(metric.rawValue), id: \.self) { type in
                            Text(SetChoice.named(type).title).tag(type)
                        }
                    }
                    .accessibilityIdentifier("exercise.lastSet")
                    if !lastSet.isEmpty {
                        Text("Last set each week · " + SetChoice.named(lastSet).hint).font(.footnote)
                    }
                }
                TextField("Notes", text: $note, prompt: Text("Notes: cues, setup, tempo"), axis: .vertical)
                    .lineLimit(2...6).editsOnTap()
                if note.trimmed.utf16.count > Limits.exerciseNote {
                    Text("Shorten notes to \(Limits.exerciseNote) characters or fewer to save.")
                        .font(.footnote).foregroundStyle(.themeBad)
                }
                // Never over notes already written. A name the library knows by an alias counts too.
                if metric != .interval, note.trimmed.isEmpty, let entry = match.entry, !entry.cues.isEmpty {
                    Button("Use coaching cues") {
                        if note.trimmed.isEmpty { note = entry.cuesAsNotes }
                    }
                    .accessibilityHint("Fills the notes with cues for \(entry.name)")
                }
                if canShare { ShareToLibrary(choice: $choice) }
                Button(stage == nil ? "Save exercise" : "Done") { saveExercise() }.disabled(!canSaveExercise)
                    .accessibilityIdentifier(stage == nil ? "Save exercise" : "exercise.stage")
                if editing { Text(editScope).font(.footnote).foregroundStyle(.themeDim) }
            case .goal(_, let exercise, let plans, let weekPlans):
                let planned = SetRules.plannedType(exercise, plan: plans[index], plans: weekPlans)
                let weighted = exercise.phoneMetric == .weighted
                let timed = exercise.phoneMetric == .time
                let perSide = Equipment.perSide(of: exercise)["amount"] == true
                Text(exercise["name"].text ?? "").font(.headline)
                    .loadingHistories($pastNames)
                Picker("Set", selection: $index) {
                    ForEach(plans.indices, id: \.self) { i in
                        Text(plans[i].plannedSummary(for: exercise, in: weekPlans)).tag(i)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("goal.set")
                .onChange(of: plans[index].id, initial: true) {
                    let plan = plans[index]
                    let goal = Goals.effective(plan)
                    weight = weighted ? goal["weight"].entryText : ""
                    reps = goal[timed ? "time" : "reps"].entryText
                    future = plan["override"]["propagate"] == true
                }
                if weighted {
                    HStack {
                        Text("Goal weight (\(exercise.unit))")
                        TextField("Weight", text: $weight).keyboardType(.decimalPad)
                            .accessibilityLabel("Goal weight").accessibilityIdentifier("goal.weight")
                    }.multilineTextAlignment(.trailing).editsOnTap()
                }
                // Historical sets can use a different counting convention.
                let units = timed ? "seconds" : "reps"
                let goalUnits = units + (perSide ? " per side" : "")
                let label = "Goal \(goalUnits)" + (planned == "amrap" ? " (at least)" : "")
                if planned == "drop" {
                    Text("The logger suggests about 80% of the previous set’s weight.").font(.footnote)
                }
                HStack {
                    Text(label)
                    TextField(timed ? "Seconds" : "Reps", text: $reps).keyboardType(weighted ? .numberPad : .decimalPad)
                        .accessibilityLabel(label).accessibilityIdentifier(timed ? "goal.seconds" : "goal.reps")
                }.multilineTextAlignment(.trailing).editsOnTap()
                if weighted {
                    HistoryFills(exercise: exercise, histories: pastNames, fillsReps: true) { load, amount in
                        weight = RecordValue.numeric(load).entryText
                        reps = RecordValue.numeric(amount).entryText
                    }
                } else {
                    let history = DoneBefore.exact(pastNames, name: exercise["name"].text ?? "",
                                                   metric: exercise["metric"].text ?? "")
                    Group {
                        if let history, history.mixed {
                            Text(!timed && history.metric == "weight_reps"
                                ? "Shared history · Reps from the heaviest sets"
                                : "Shared history · Includes other ways of logging this exercise")
                                .font(.footnote).foregroundStyle(.themeDim)
                        }
                        let fills = timed ? history?.timeSuggestions : history?.suggestions
                        if let last = fills?.last {
                            Button("Last · \(RecordValue.numeric(last).formatted) \(units)") {
                                reps = RecordValue.numeric(last).entryText
                            }
                        }
                        if let best = fills?.best {
                            Button("Best · \(RecordValue.numeric(best).formatted) \(units)") {
                                reps = RecordValue.numeric(best).entryText
                            }
                        }
                    }
                    Text("Generated · \(plans[index][timed ? "goalTime" : "goalReps"].formatted) \(goalUnits)")
                        .foregroundStyle(.themeDim)
                }
                Toggle("Apply to future weeks", isOn: $future)
                Button("Save goal") {
                    let plan = plans[index].id, id = program, propagate = future
                    if weighted {
                        let w = weight.weight, r = reps.repCount()
                        model.save { tx, stamp in
                            try tx.setGoal(program: id, plan: plan, weight: w, reps: r, future: propagate, stamp)
                        }
                    } else if let count = reps.amount {
                        model.save { tx, stamp in
                            if timed {
                                try tx.setGoal(program: id, plan: plan, seconds: count, future: propagate, stamp)
                            } else {
                                try tx.setGoal(program: id, plan: plan, reps: count, future: propagate, stamp)
                            }
                        }
                    }
                }
                .disabled(weighted ? ((weight.isEmpty && reps.isEmpty) || (!weight.isEmpty && weight.weight == nil)
                          || (!reps.isEmpty && reps.repCount() == nil)) : reps.amount == nil)
                if Goals.overridden(plans[index]), let metric = exercise.phoneMetric {
                    Button("Reset to generated") {
                        let plan = plans[index].id, id = program
                        model.save { tx, stamp in try tx.clearGoal(program: id, plan: plan, metric: metric, stamp) }
                    }
                }
                EditorHistoryButton(exercise: exercise)
            }
        }
        .navigationBarBackButtonHidden(stage != nil)
        .interactiveDismissDisabled(stage != nil)
        .environment(\.editMode, .constant(metric == .interval ? .active : .inactive))
        .disabled(model.saving)
        .scrollDismissesKeyboard(.immediately)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                switch editor {
                case .programs, .finished, .swap:
                    Button("Cancel", systemImage: "xmark") { model.editor = nil }
                        .labelStyle(.iconOnly).disabled(model.saving)
                default:
                    Button("Cancel") {
                        if stage == nil { model.editor = nil } else { dismiss() }
                    }.disabled(model.saving)
                }
            }
        }
        .keyboardDone()
    }

    private var editScope: String {
        let when = model.snapshot?.draft == nil
            ? "Changes apply from the current week on. Finished weeks and logged sets stay as they are, and so do goals you set by hand."
            : "Goals you set by hand stay as they are."
        return stage == nil ? when : when + " Save the program to keep the change."
    }

    private var validRange: Bool {
        if metric == .interval { return interval.value != nil }
        guard let parsed = RepRange(range), parsed.seconds == (metric == .time), parsed.maximum <= Double(Limits.value),
              metric != .weighted || (Int(exactly: parsed.maximum) != nil && Int(exactly: parsed.minimum) != nil)
        else { return false }
        return range.utf16.count <= 40
    }

    private var canSaveExercise: Bool {
        guard name.validName, validRange, restSeconds != nil, note.trimmed.utf16.count <= Limits.exerciseNote
        else { return false }
        return metric != .weighted || ((weight.trimmed.isEmpty || weight.weight != nil)
            && (increment.weight ?? .infinity) <= 1000)
    }

    private var restSeconds: Int64? {
        guard let value = Int64(rest.trimmed), (0...3600).contains(value) else { return nil }
        return value
    }

    private func startOneOff(from day: RecordKey? = nil) {
        let title = name.trimmed
        model.save { tx, stamp in try tx.startOneOff(name: title, from: day, stamp) }
    }

    private func saveExercise() {
        guard canSaveExercise, let restSeconds else { return }
        var fields = metric.exerciseInput(name: name.trimmed, sets: sets, range: range, restSeconds: restSeconds,
                                         unit: unit, increment: increment.weight, progression: progression,
                                         startWeight: weight.weight, repsPerSide: nil,
                                         lastSet: lastSet, notes: note.trimmed,
                                         timer: metric == .interval ? interval.value : nil, bar: bar).fields ?? [:]
        fields["perSide"] = metric == .interval ? nil : sides
        let input = RecordValue.object(fields)
        let id = program
        let shared = canShare ? choice.suggestion(name: name, metric: metric) : nil
        switch editor {
        case .exercise(_, let day):
            model.save(sharing: shared) { tx, stamp in try tx.addExercise(program: id, day: day, input: input, stamp) }
        case .editExercise(_, let exercise):
            if let stage {
                stage(input)
                dismiss()
            } else {
                model.correct(.editExercise(program: id, exercise: exercise, input: input))
            }
        case .workoutExercise(let target):
            model.save(sharing: shared) { tx, stamp in try tx.addWorkoutExercise(target, input: input, stamp) }
        default: break
        }
    }
}


private struct SwapCard: View {
    @Environment(TrainingModel.self) private var model
    @Environment(\.workoutTheme) private var theme
    let target: WorkoutTarget
    let exercise: RecordValue
    let count: Int
    @State private var name = ""
    @State private var weight = ""
    @State private var showCues = false
    @State private var histories: [RepsHistory] = []
    @FocusState private var focus: String?

    var body: some View {
        let library = model.library
        let metric = exercise["metric"].text ?? "weight_reps"
        let original = exercise["name"].text ?? ""
        let suggestions = name.trimmed.isEmpty ? library.swaps(for: original, metric: metric) : []
        VStack(alignment: .leading, spacing: 16) {
            Text("Swap for today").font(.title.bold()).accessibilityAddTraits(.isHeader)
            WorkoutCard {
                VStack(alignment: .leading, spacing: 14) {
                    Text("\(original) · \(count) open \(count == 1 ? "set" : "sets")").font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Replacement name").font(.subheadline.bold())
                    WorkoutField(label: "Replacement name", id: "Replacement name",
                                 prompt: "Name", text: $name, focus: $focus)
                        .autocorrectionDisabled()
                    // The weight field stays next to the name. Below the suggestions it sat
                    // half under the keyboard's bar, which takes the taps there.
                    if exercise.phoneMetric == .weighted {
                        let label = "Starting weight (\(exercise.unit))"
                        Text(label).font(.subheadline.bold())
                        WorkoutField(label: label, id: "swap.weight", prompt: "Optional",
                                     text: $weight, focus: $focus, keyboard: .decimalPad)
                    } else {
                        Text(exercise.phoneMetric == .time ? "Time" : "Reps only")
                    }
                    // One tap fills the weight last used for this name, when it means the same load.
                    HistoryFills(exercise: Swaps.differentExercise(exercise, name: name, startWeight: nil),
                                 histories: histories) { load, _ in
                        weight = RecordValue.numeric(load).entryText
                    }
                    if weight.trimmed.isEmpty {
                        ForEach(suggestions) { entry in
                            if let last = HistoryFill.lastSwap(entry.name, replacing: exercise, histories: histories),
                               let load = last.weight {
                                swapNow(entry, weight: load, perSide: last.weightPerSide)
                            }
                        }
                    }
                    // A timer can be swapped for anything, as on web.
                    LibraryHelp(match: library.match(name, metric: exercise.phoneMetric == .interval ? nil : metric),
                                similar: suggestions,
                                headingStyle: AnyShapeStyle(theme.dim), showCues: $showCues) {
                        name = $0.name
                        focus = nil
                    }
                    .tint(theme.ink)
                    Button("Save swap") {
                        let title = name.trimmed, start = weight.weight
                        model.correct(.swapToday(target, exercise: exercise.id, name: title, startWeight: start))
                    }
                    .buttonStyle(SwapSaveStyle())
                    .disabled(!name.validName || (!weight.trimmed.isEmpty && weight.weight == nil))
                }
            }
            Text("Logged sets stay where they are. You can give the open sets back until you log or skip a set on the replacement.")
                .font(.subheadline).foregroundStyle(theme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .loadingHistories($histories)
    }

    private func swapNow(_ entry: LibraryEntry, weight: Double, perSide: Bool) -> some View {
        let load = "\(RecordValue.numeric(weight).entryText) \(exercise.unit)" + (perSide ? " per side" : "")
        return Button {
            model.correct(.swapToday(target, exercise: exercise.id, name: entry.name, startWeight: weight))
        } label: {
            VStack(spacing: 3) {
                Text("Swap to \(entry.name)")
                Text("Last weight · \(load)").font(.subheadline)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(WorkoutButtonStyle(variant: .secondary, size: .medium, expand: true))
        .accessibilityLabel("Swap to \(entry.name)")
        .accessibilityValue("Last weight · \(load)")
        .accessibilityHint("Swaps today's open sets immediately. You can give them back until you log one.")
        .accessibilityIdentifier("swap.now.\(entry.id)")
    }
}

// Retain contrast for the unavailable action until a valid replacement is entered.
private struct SwapSaveStyle: ButtonStyle {
    @Environment(\.workoutTheme) private var theme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.bold())
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(enabled ? theme.onInk : theme.dim)
            .background(enabled ? (configuration.isPressed ? theme.inkPressed : theme.ink) : theme.base,
                        in: .rect(cornerRadius: 12))
            .contentShape(Rectangle())
    }
}
