import SwiftUI
import WorkoutDomain
import WorkoutStore

enum Editor: Identifiable {
    case programs(ProgramLineup)
    case renameDraft(RecordValue, ProgramLineup)
    case plates(String?)
    case load(WorkoutTarget, RecordValue)
    case day(RecordKey)
    case oneOff
    case swap(WorkoutTarget, RecordValue, Int)
    case workoutExercise(WorkoutTarget)
    case workoutNote(WorkoutTarget, RecordValue, String)
    case exercise(RecordKey, RecordKey)
    case goal(RecordKey, RecordValue, [RecordValue], [RecordValue])

    var programID: RecordKey? {
        switch self {
        case .day(let id), .exercise(let id, _), .goal(let id, _, _, _): id
        default: nil
        }
    }
    var id: String {
        switch self {
        case .programs: "programs"
        case .renameDraft: "renameDraft"
        case .plates: "plates"
        case .load: "load"
        case .day: "day"
        case .oneOff: "oneOff"
        case .swap: "swap"
        case .workoutExercise: "workoutExercise"
        case .workoutNote: "workoutNote"
        case .exercise: "exercise"
        case .goal: "goal"
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var validName: Bool { !trimmed.isEmpty && trimmed.utf16.count <= Limits.name }
    var amount: Double? { WeightEntry.parse(trimmed) }
    var weight: Double? { amount }
    func repCount() -> Int? {
        guard let n = Int(trimmed), (1...Limits.value).contains(n) else { return nil }
        return n
    }
}

extension RecordValue {
    // Display summaries round and group numbers. Keep editable values lossless.
    var entryText: String {
        if let int { return String(int) }
        guard let number else { return "" }
        return WeightEntry.format(number)
    }
}

struct NewProgramView: View {
    let lineup: ProgramLineup

    var body: some View {
        Form {
            RecentlyDeleted(lineup: lineup)
            ProgramCreation(lineup: lineup)
            OneOffButton()
            HomeTools()
        }
        .scrollDismissesKeyboard(.immediately)
    }
}

private struct HomeTools: View {
    @Environment(TrainingModel.self) private var model

    var body: some View {
        Button("Program files", systemImage: "doc") { model.showProgramFiles = true }
            .accessibilityHint("Import a program or export one from this iPhone")
        Button("Bar and plates", systemImage: "dumbbell") { model.editor = .plates(nil) }
    }
}

private struct OneOffButton: View {
    @Environment(TrainingModel.self) private var model
    var body: some View {
        Button("Start one-off workout", systemImage: "bolt") { model.editor = .oneOff }
    }
}

struct ProgramView: View {
    @Environment(TrainingModel.self) private var model
    let lineup: ProgramLineup
    let programs: [TrainingProgram]

    var body: some View {
        List {
            if let notice = model.copyNotice {
                Label(notice, systemImage: "checkmark.circle")
            } else if let id = model.createdInactive, let entry = lineup.schedule.entry(id), entry.status == .inactive {
                Label("\(entry.name) created. Find it under Inactive in Programs.", systemImage: "checkmark.circle")
            }
            RecentlyDeleted(lineup: lineup)
            if programs.isEmpty {
                Section("No current program") {
                    Button("Choose or create a program") { model.editor = .programs(lineup) }
                }
            }
            if programs.count > 1 {
                Picker("Workouts", selection: Binding(get: { lineup.view }, set: { choice in
                    let review = lineup
                    model.save { tx, stamp in try tx.setWorkoutListView(choice, reviewing: review, stamp) }
                })) {
                    Text("By program").tag(WorkoutListView.programs)
                    Text("Combined").tag(WorkoutListView.combined)
                }
                .pickerStyle(.segmented)
            }
            if programs.count > 1, lineup.view == .combined {
                Section {
                    ForEach(programs, id: \.program.id) { program in
                        summary(program)
                    }
                } footer: {
                    Text("Choose By program to edit days, exercises and goals.")
                }
                Section("This week’s workouts") {
                    ForEach(combinedDays, id: \.day.id) { item in
                        combinedRow(item)
                    }
                }
            } else {
                ForEach(programs, id: \.program.id) { program in
                    header(program)
                    let progress = program.progress
                    let entry = lineup.schedule.current.first { $0.id == program.program.id }
                    let context = entry.map { "\($0.type.rawValue.capitalized) · \($0.name)" }
                    let week = progress.currentWeek
                    let next = progress.nextDay(week: week)?.id
                    ForEach(progress.days, id: \.id) { day in
                        DaySection(program: program, day: day, week: week,
                                   context: programs.count > 1 ? context : nil,
                                   suggested: day.id == next)
                    }
                }
            }
            if !programs.isEmpty {
                Button("Manage programs", systemImage: "list.bullet.rectangle") { model.editor = .programs(lineup) }
            }
            OneOffButton()
            HomeTools()
        }
    }

    private func summary(_ program: TrainingProgram) -> some View {
        let id = program.program.id
        let entry = lineup.schedule.current.first { $0.id == id }
        let progress = program.progress
        return VStack(alignment: .leading, spacing: 4) {
            Text("Current \(entry?.type.rawValue ?? "") program").font(.subheadline).foregroundStyle(.secondary)
            Text(entry?.name ?? "").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Week \(progress.currentWeek) of \(progress.weeks)")
            if let next = lineup.schedule.next(after: id) { Text("Queued next · \(next.name)") }
        }
    }

    private func combinedRow(_ item: ScheduledDay) -> some View {
        let day = item.day.id
        let name = item.day["name"].text ?? ""
        let id = item.program.program.id
        let week = item.program.progress.currentWeek
        let training = item.program.day(day, week: week)
        let supported = training.supportsPhoneLogging
        let state = item.done ? "Done" : (item.suggested ? "Up next" : "Planned")
        return Button {
            model.save { tx, stamp in
                try tx.startWorkout(program: id, day: day, week: week, stamp)
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.headline)
                Text(item.context).foregroundStyle(.secondary)
                if item.done {
                    Label("Done", systemImage: "checkmark.circle")
                } else if !supported {
                    Text("Use the web app to log this day.")
                } else {
                    Label(item.suggested ? "Start · Up next" : "Start workout", systemImage: "play.fill")
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .disabled(item.done || !supported)
        .accessibilityLabel(item.done || !supported ? "\(name), \(item.context)" : "Start \(name), \(item.context)")
        .accessibilityValue(item.done || supported ? state : "Use the web app to log this day")
    }

    @ViewBuilder private func header(_ program: TrainingProgram) -> some View {
        let id = program.program.id
        let progress = program.progress
        let entry = lineup.schedule.current.first { $0.id == id }
        let name = entry?.name ?? ""
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.title.bold()).accessibilityAddTraits(.isHeader)
                Text("Week \(progress.currentWeek) of \(progress.weeks)").foregroundStyle(.secondary)
                if let next = lineup.schedule.next(after: id) { Text("Queued next · \(next.name)") }
            }
            Button("Add day", systemImage: "plus") { model.editor = .day(id) }
                .accessibilityLabel(programs.count > 1 ? "Add day to \(name), \(entry?.type.rawValue ?? "")" : "Add day")
        } header: {
            if let entry { Text("Current \(entry.type.rawValue) program").textCase(nil) }
        }
    }

    private struct ScheduledDay {
        let program: TrainingProgram
        let day: RecordValue
        let context: String
        let suggested, done: Bool
    }

    private var combinedDays: [ScheduledDay] {
        var rows = [ScheduledDay]()
        for (program, entry) in zip(programs, lineup.schedule.current) {
            let progress = program.progress
            let week = progress.currentWeek
            let next = progress.nextDay(week: week)?.id
            for day in progress.days where !progress.plansFor(day: day.id, week: week).isEmpty {
                rows.append(.init(program: program, day: day,
                                  context: "\(entry.type.rawValue.capitalized) · \(entry.name) · Week \(week)",
                                  suggested: day.id == next, done: progress.complete(day: day.id, week: week)))
            }
        }
        return rows.filter { !$0.done } + rows.filter(\.done)
    }
}

struct DaySection: View {
    @Environment(TrainingModel.self) private var model
    let program: TrainingProgram
    let day: RecordValue
    let week: Int
    let context: String?
    let suggested: Bool

    var body: some View {
        let training = program.day(day.id, week: week)
        let name = day["name"].text ?? ""
        let id = program.program.id
        let supported = training.supportsPhoneLogging
        Section {
            ForEach(training.exercises, id: \.id) { exercise in
                let plans = training.plans.filter { $0["exerciseId"].key == exercise.id && training.logs[$0.id] == nil }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(training.title(exercise)).font(.headline)
                        Spacer()
                        if supported, let metric = exercise.phoneMetric, metric != .interval {
                            let last = SetChoice.named(SetRules.lastSetFor(metric.rawValue, exercise["lastSet"].text))
                            Menu {
                                ForEach([SetChoice.normal] + SetRules.allowedLastSet(metric.rawValue).compactMap(SetChoice.init(rawValue:)), id: \.self) { option in
                                    Button(option.title) {
                                        model.save { tx, stamp in
                                            try tx.planLastSet(program: id, exercise: exercise, type: option, stamp)
                                        }
                                    }.accessibilityHint(option.hint)
                                }
                            } label: {
                                Text("Last set · \(last.title)").frame(minHeight: 44)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("\(training.title(exercise)), last set each week, \(last.title)")
                        }
                    }
                    ForEach(supported ? plans : [], id: \.id) { plan in
                        Text(plan.plannedSummary(for: exercise, in: training.plans)).font(.subheadline)
                    }
                    if supported, !plans.isEmpty, exercise.phoneMetric != .interval {
                        Button("Set manual goal") { model.editor = .goal(id, exercise, plans, training.plans) }
                            .buttonStyle(.borderless)
                    }
                }
                if let index = training.exercises.firstIndex(of: exercise), index + 1 < training.exercises.count {
                    let next = training.exercises[index + 1]
                    let linked = Supersets.linked(exercise, next)
                    Button(linked ? "Unlink superset" : "Superset with next", systemImage: linked ? "link.badge.plus" : "link") {
                        model.save { tx, stamp in
                            try tx.linkToNext(program: id, day: day.id, week: week, exercise: exercise.id,
                                              next: next.id, link: !linked, stamp)
                        }
                    }
                }
            }
            Button("Add exercise", systemImage: "plus") { model.editor = .exercise(id, day.id) }
                .accessibilityLabel(context.map { "Add exercise to \(name), \($0)" } ?? "Add exercise to \(name)")
            if program.program["draft"] == true {
                if let note = day["notes"].text { Text(note).foregroundStyle(.secondary) }
            } else if !supported, training.next != nil {
                Text("This day contains a set the phone cannot log.")
            } else if training.next != nil {
                Button("Start workout", systemImage: "play.fill") {
                    let dayID = day.id, number = week
                    model.save { tx, stamp in
                        try tx.startWorkout(program: id, day: dayID, week: number, stamp)
                    }
                }
                .accessibilityLabel(context.map { "Start \(name), \($0)" } ?? "Start \(name)")
                .buttonStyle(.borderedProminent)
            } else if !training.plans.isEmpty {
                Label("All sets logged", systemImage: "checkmark.circle")
            }
        } header: {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.headline)
                if let context { Text(context) }
                if suggested { Label("Up next", systemImage: "arrow.right.circle") }
            }
            .textCase(nil)
        }
    }
}

struct ProgramEditor: View {
    @Environment(TrainingModel.self) private var model
    let program: RecordKey
    let editor: Editor
    @State private var name = ""
    @State private var sets = 3
    @State private var rest = "90"
    @State private var note = ""
    @State private var metric = PhoneMetric.weighted
    @State private var interval = IntervalDraft()
    @State private var repsPerSide: Bool?
    @State private var lastSet = ""
    @State private var history: RepsHistory?
    @State private var range = "8-12"
    @State private var weight = ""
    @State private var unit = "kg"
    @State private var increment = "2.5"
    @State private var bar: String?
    @State private var progression = "double_progression"
    @State private var reps = ""
    @State private var future = false
    @State private var index = 0
    @State private var showCues = false
    private let library = ExerciseLibrary.builtIn

    var body: some View {
        Form {
            switch editor {
            case .plates(let unit):
                if let settings = model.snapshot?.equipment { PlatesEditor(source: settings, unit: unit) }
            case .load(let target, let exercise):
                ExerciseLoadEditor(target: target, exercise: exercise)
            case .renameDraft(let row, let review):
                TextField("Program name", text: $name).onAppear { name = row["name"].text ?? "" }
                Button("Save name") {
                    let title = name
                    model.save { tx, stamp in try tx.renameDraft(row.id, to: title, reviewing: review, stamp) }
                }.disabled(!name.validName)
            case .programs(let lineup):
                ProgramLineupView(lineup: lineup)
            case .day:
                TextField("Day name", text: $name)
                Button("Save day") {
                    let title = name.trimmed, id = program
                    model.save { tx, stamp in try tx.addDay(program: id, name: title, stamp) }
                }.disabled(!name.validName)
            case .oneOff:
                Section("One-off workout") {
                    TextField("Workout name (optional)", text: $name)
                    Button("Start blank workout") { startOneOff() }
                        .disabled(name.trimmed.utf16.count > Limits.name)
                }
                if let past = model.snapshot?.pastOneOffs, !past.isEmpty {
                    Section("Start like an earlier workout") {
                        ForEach(past, id: \.self) { item in
                            Button {
                                startOneOff(from: item["dayId"].key)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(item["name"].text ?? "")
                                    Text(item["exercises"].elements?.compactMap(\.text).joined(separator: ", ") ?? "")
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            .disabled(name.trimmed.utf16.count > Limits.name)
                        }
                    }
                }
            case .workoutNote(let target, let exercise, let current):
                Section(exercise["name"].text ?? "") {
                    TextField("Workout note", text: $note, axis: .vertical)
                        .lineLimit(3...8)
                        .onChange(of: exercise.id, initial: true) { note = current }
                    Button("Save note") {
                        let text = note.trimmed
                        model.save { tx, stamp in
                            try tx.setWorkoutNote(target, exercise: exercise.id, text: text, stamp)
                        }
                    }
                    .disabled(note.trimmed.utf16.count > Limits.exerciseNote || note.trimmed == current)
                }
            case .swap(let target, let exercise, let count):
                // As on web: similar exercises first, then any name, offering ones logged the same way.
                let metric = exercise["metric"].text ?? "weight_reps"
                Section("Swap for today") {
                    Text("\(exercise["name"].text ?? "") · \(count) open sets")
                    TextField("Replacement name", text: $name).autocorrectionDisabled()
                    LibraryHelp(match: library.match(name, metric: metric),
                                similar: name.trimmed.isEmpty
                                    ? library.swaps(for: exercise["name"].text ?? "", metric: metric) : [],
                                showCues: $showCues) { name = $0.name }
                    if exercise.phoneMetric == .weighted {
                        TextField("Starting weight (\(exercise.unit))", text: $weight)
                            .keyboardType(.decimalPad).accessibilityIdentifier("swap.weight")
                    } else {
                        Text(exercise.phoneMetric == .time ? "Time" : "Reps only")
                    }
                    Button("Save swap") {
                        let title = name.trimmed, start = weight.weight
                        model.save(edit: .swap) { tx, stamp in
                            try tx.quickSwap(target, exercise: exercise.id, name: title, startWeight: start, stamp)
                        }
                    }
                    .disabled(!name.validName || (!weight.trimmed.isEmpty && weight.weight == nil))
                }
                Text("Logged sets stay where they are. You can give the open sets back until you log or skip a set on the replacement.")
                    .foregroundStyle(.secondary)
            case .exercise, .workoutExercise:
                let match = library.match(name, metric: metric.rawValue)
                Picker("Metric", selection: $metric) {
                    Text("Weight and reps").tag(PhoneMetric.weighted)
                    Text("Reps only").tag(PhoneMetric.repsOnly)
                    Text("Time").tag(PhoneMetric.time)
                    Text("Timer").tag(PhoneMetric.interval)
                }
                .pickerStyle(.segmented)
                .onChange(of: metric) {
                    if metric == .interval { sets = 1 }
                    range = metric == .time ? "30s-45s" : metric == .weighted ? "8-12" : "8-15"
                    lastSet = SetRules.lastSetFor(metric.rawValue, lastSet) ?? ""
                }
                TextField("Exercise name", text: $name).autocorrectionDisabled()
                if metric == .interval {
                    IntervalEditor(draft: $interval)
                } else {
                    LibraryHelp(match: match, showCues: $showCues) { name = $0.name }
                }
                if metric == .weighted {
                    TextField("Starting weight", text: $weight).keyboardType(.decimalPad)
                } else if metric != .interval {
                    Toggle(metric == .time ? "Seconds per side" : "Reps per side", isOn: Binding(
                        get: { repsPerSide ?? (Equipment.guessPerSide(name: name, metric: metric.rawValue)["amount"] == true) },
                        set: { repsPerSide = $0 }
                    ))
                }
                Stepper("\(sets) sets", value: $sets, in: 1...Limits.sets)
                if metric != .interval {
                    let rangeLabel = metric == .time ? "Time range" : "Rep range"
                    LabeledContent(rangeLabel) { TextField(rangeLabel, text: $range).multilineTextAlignment(.trailing) }
                }
                if metric == .time && !validRange {
                    Text("Use seconds or minutes, like 30s-45s or 1m.").font(.footnote)
                }
                LabeledContent("Rest (seconds)") {
                    TextField("0–3600", text: $rest).keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing).accessibilityIdentifier("exercise.rest")
                }
                if metric == .weighted {
                    Picker("Unit", selection: $unit) {
                        Text("kg").tag("kg")
                        Text("lb").tag("lb")
                    }.pickerStyle(.segmented)
                    BarPicker(name: name, bar: $bar)
                    Picker("Progression", selection: $progression) {
                        Text("Double progression").tag("double_progression")
                        Text("Fixed increment").tag("fixed_increment")
                    }
                    LabeledContent("Increment") {
                        TextField("Increment", text: $increment).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("exercise.increment")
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
                    .lineLimit(2...6)
                if note.trimmed.utf16.count > Limits.exerciseNote {
                    Text("Shorten notes to \(Limits.exerciseNote) characters or fewer to save.")
                        .font(.footnote).foregroundStyle(.red)
                }
                // Never over notes already written. A name the library knows by an alias counts too.
                if metric != .interval, note.trimmed.isEmpty, let entry = match.entry, !entry.cues.isEmpty {
                    Button("Use coaching cues") {
                        if note.trimmed.isEmpty { note = entry.cuesAsNotes }
                    }
                    .accessibilityHint("Fills the notes with cues for \(entry.name)")
                }
                Button("Save exercise") { saveExercise() }.disabled(!canSaveExercise)
            case .goal(_, let exercise, let plans, let weekPlans):
                let planned = SetRules.plannedType(exercise, plan: plans[index], plans: weekPlans)
                let weighted = exercise.phoneMetric == .weighted
                let timed = exercise.phoneMetric == .time
                let perSide = Equipment.perSide(of: exercise)["amount"] == true
                Text(exercise["name"].text ?? "").font(.headline)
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
                    }.multilineTextAlignment(.trailing)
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
                }.multilineTextAlignment(.trailing)
                if !weighted {
                    Group {
                        if let history, history.mixed {
                            Text(!timed && history.metric == "weight_reps"
                                ? "Shared history · Reps from the heaviest sets"
                                : "Shared history · Includes other ways of logging this exercise")
                                .font(.footnote).foregroundStyle(.secondary)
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
                        .foregroundStyle(.secondary)
                        .task(id: exercise.id) {
                            // Optional suggestions never change the goal until tapped.
                            let key = RepsHistory.key(exercise["name"].text ?? "", metric: exercise["metric"].text ?? "")
                            let past = try? await model.history(LocalDates(calendar: .current))
                            if !Task.isCancelled { history = past?.exerciseHistories.first { $0.id == key } }
                        }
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
            }
        }
        .disabled(model.saving)
        .scrollDismissesKeyboard(.immediately)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { model.editor = nil }.disabled(model.saving)
            }
            ToolbarItem(placement: .keyboard) { DismissKeyboard() }
        }
        .modifier(SaveFailureAlert(inEditor: true))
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
        let input = metric.exerciseInput(name: name.trimmed, sets: sets, range: range, restSeconds: restSeconds,
                                         unit: unit, increment: increment.weight, progression: progression,
                                         startWeight: weight.weight, repsPerSide: repsPerSide,
                                         lastSet: lastSet, notes: note.trimmed,
                                         timer: metric == .interval ? interval.value : nil, bar: bar)
        let id = program
        switch editor {
        case .exercise(_, let day):
            model.save { tx, stamp in try tx.addExercise(program: id, day: day, input: input, stamp) }
        case .workoutExercise(let target):
            model.save { tx, stamp in try tx.addWorkoutExercise(target, input: input, stamp) }
        default: break
        }
    }
}

struct DismissKeyboard: View {
    var body: some View {
        Button("Done") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
    }
}
