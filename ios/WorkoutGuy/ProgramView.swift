import SwiftUI
import WorkoutDomain
import WorkoutStore

enum Editor: Identifiable {
    case programs(ProgramLineup)
    case day(RecordKey)
    case oneOff
    case swap(WorkoutTarget, RecordValue, Int)
    case workoutExercise(WorkoutTarget)
    case workoutNote(WorkoutTarget, RecordValue, String)
    case exercise(RecordKey, RecordKey)
    case goal(RecordKey, RecordValue, [RecordValue])

    var programID: RecordKey? {
        switch self {
        case .day(let id), .exercise(let id, _), .goal(let id, _, _): id
        default: nil
        }
    }
    var id: String {
        switch self {
        case .programs: "programs"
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
    var weight: Double? {
        WeightEntry.parse(trimmed)
    }
    func repCount(allowZero: Bool = false) -> Int? {
        let minimum = allowZero ? 0 : 1
        guard let n = Int(trimmed), (minimum...Limits.value).contains(n) else { return nil }
        return n
    }
}

private extension RecordValue {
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
            ProgramCreation(lineup: lineup)
            OneOffButton()
            ProgramFilesButton()
        }
        .scrollDismissesKeyboard(.immediately)
    }
}

private struct ProgramFilesButton: View {
    @State private var showing = false

    var body: some View {
        Button("Program files", systemImage: "doc") { showing = true }
            .accessibilityHint("Import a program or export one from this iPhone")
            .sheet(isPresented: $showing) { ProgramFilesView() }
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
            ProgramFilesButton()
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

private extension TrainingDay {
    var supportsPhoneLogging: Bool { exercises.allSatisfy { $0["metric"] == "weight_reps" } }
}

private struct DaySection: View {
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
                    Text(training.title(exercise)).font(.headline)
                    ForEach(supported ? plans : [], id: \.id) { plan in
                        Text(plan.summary(unit: exercise.unit)).font(.subheadline)
                    }
                    if supported, !plans.isEmpty {
                        Button("Set manual goal") { model.editor = .goal(id, exercise, plans) }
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
            if !supported, training.next != nil {
                Text("Use the web app to log this day. This iPhone supports weight and reps only.")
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
    @State private var range = "8-12"
    @State private var weight = ""
    @State private var unit = "kg"
    @State private var increment = "2.5"
    @State private var progression = "double_progression"
    @State private var reps = ""
    @State private var future = false
    @State private var index = 0
    @State private var showCues = false
    private let library = ExerciseLibrary.builtIn

    var body: some View {
        Form {
            switch editor {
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
                    TextField("Starting weight (\(exercise.unit))", text: $weight)
                        .keyboardType(.decimalPad).accessibilityIdentifier("swap.weight")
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
                // This form only makes weight and reps exercises, so only those are suggested.
                let match = library.match(name, metric: "weight_reps")
                TextField("Exercise name", text: $name).autocorrectionDisabled()
                LibraryHelp(match: match, showCues: $showCues) { name = $0.name }
                Stepper("\(sets) sets", value: $sets, in: 1...Limits.sets)
                LabeledContent("Rep range") { TextField("Rep range", text: $range).multilineTextAlignment(.trailing) }
                TextField("Starting weight", text: $weight).keyboardType(.decimalPad)
                LabeledContent("Rest (seconds)") {
                    TextField("0–3600", text: $rest).keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing).accessibilityIdentifier("exercise.rest")
                }
                Picker("Unit", selection: $unit) {
                    Text("kg").tag("kg")
                    Text("lb").tag("lb")
                }.pickerStyle(.segmented)
                Picker("Progression", selection: $progression) {
                    Text("Double progression").tag("double_progression")
                    Text("Fixed increment").tag("fixed_increment")
                }
                LabeledContent("Increment") {
                    TextField("Increment", text: $increment).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                }
                TextField("Notes", text: $note, prompt: Text("Notes: cues, setup, tempo"), axis: .vertical)
                    .lineLimit(2...6)
                if note.trimmed.utf16.count > Limits.exerciseNote {
                    Text("Shorten notes to \(Limits.exerciseNote) characters or fewer to save.")
                        .font(.footnote).foregroundStyle(.red)
                }
                // Never over notes already written. A name the library knows by an alias counts too.
                if note.trimmed.isEmpty, let entry = match.entry, !entry.cues.isEmpty {
                    Button("Use coaching cues") {
                        if note.trimmed.isEmpty { note = entry.cuesAsNotes }
                    }
                    .accessibilityHint("Fills the notes with cues for \(entry.name)")
                }
                Button("Save exercise") { saveExercise() }.disabled(!canSaveExercise)
            case .goal(_, let exercise, let plans):
                Text(exercise["name"].text ?? "").font(.headline)
                Picker("Set", selection: $index) {
                    ForEach(plans.indices, id: \.self) { i in
                        Text(plans[i].summary(unit: exercise.unit)).tag(i)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("goal.set")
                .onChange(of: plans[index].id, initial: true) {
                    let plan = plans[index]
                    let goal = Goals.effective(plan)
                    weight = goal["weight"].entryText
                    reps = goal["reps"].entryText
                    future = plan["override"]["propagate"] == true
                }
                HStack {
                    Text("Goal weight (\(exercise.unit))")
                    TextField("Weight", text: $weight).keyboardType(.decimalPad)
                        .accessibilityLabel("Goal weight").accessibilityIdentifier("goal.weight")
                }.multilineTextAlignment(.trailing)
                HStack {
                    Text("Goal reps")
                    TextField("Reps", text: $reps).keyboardType(.numberPad)
                        .accessibilityLabel("Goal reps").accessibilityIdentifier("goal.reps")
                }.multilineTextAlignment(.trailing)
                Toggle("Apply to future weeks", isOn: $future)
                Button("Save goal") {
                    let plan = plans[index].id, id = program, w = weight.weight, r = reps.repCount(), propagate = future
                    model.save { tx, stamp in
                        try tx.setGoal(program: id, plan: plan, weight: w, reps: r, future: propagate, stamp)
                    }
                }
                .disabled((weight.isEmpty && reps.isEmpty) || (!weight.isEmpty && weight.weight == nil)
                          || (!reps.isEmpty && reps.repCount() == nil))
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
        guard let parsed = RepRange(range), !parsed.seconds, parsed.maximum <= Double(Limits.value),
              Int(exactly: parsed.maximum) != nil, Int(exactly: parsed.minimum) != nil else { return false }
        return range.utf16.count <= 40
    }

    private var canSaveExercise: Bool {
        guard name.validName, validRange, restSeconds != nil, weight.weight != nil else { return false }
        return (increment.weight ?? .infinity) <= 1000 && note.trimmed.utf16.count <= Limits.exerciseNote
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
        guard let start = weight.weight, let step = increment.weight, let restSeconds else { return }
        var fields: RecordValue.Fields = [
            "name": .string(name.trimmed), "metric": "weight_reps", "defaultSets": .integer(Int64(sets)),
            "repRange": .string(range), "startWeight": .numeric(start), "restSeconds": .integer(restSeconds),
            "progression": ["unit": .string(unit), "increment": .numeric(step), "type": .string(progression)],
        ]
        // As on web, blank notes are left out.
        if !note.trimmed.isEmpty { fields["notes"] = .string(note.trimmed) }
        let input = RecordValue.object(fields)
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
