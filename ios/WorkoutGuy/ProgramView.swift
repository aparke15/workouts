import SwiftUI
import WorkoutDomain
import WorkoutStore

enum Editor: Identifiable {
    case day
    case exercise(RecordKey)
    case goal(RecordValue, [RecordValue])
    var id: String {
        switch self {
        case .day: "day"
        case .exercise: "exercise"
        case .goal: "goal"
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var validName: Bool { !trimmed.isEmpty && trimmed.utf16.count <= Limits.name }
    var weight: Double? {
        let text = trimmed.replacingOccurrences(of: ",", with: ".")
        guard let value = Double(text), (0...Double(Limits.value)).contains(value) else { return nil }
        return value
    }
    var reps: Int? {
        guard let n = Int(trimmed), (1...Limits.value).contains(n) else { return nil }
        return n
    }
}

struct NewProgramView: View {
    @Environment(TrainingModel.self) private var model
    @State private var name = ""
    @State private var weeks = 4

    var body: some View {
        Form {
            Section {
                Text("New program").font(.title.bold())
                TextField("Program name", text: $name).submitLabel(.done)
                Stepper("\(weeks) weeks", value: $weeks, in: 1...Limits.weeks)
            } footer: {
                Text("Saved on this iPhone. You can train offline.")
            }
            Button("Create program") {
                let title = name.trimmed, length = weeks
                model.save { tx, stamp in
                    let id = try tx.createProgram(name: title, weeks: length, stamp)
                    try tx.activate(id, stamp)
                }
            }
            .disabled(!name.validName)
        }
    }
}

struct ProgramView: View {
    @Environment(TrainingModel.self) private var model
    let program: TrainingProgram

    var body: some View {
        @Bindable var model = model
        let progress = program.progress
        let week = progress.currentWeek
        let id = program.program.id
        List {
            Section {
                Text(program.program["name"].text ?? "").font(.title.bold())
                Text("Week \(week) of \(progress.weeks)").foregroundStyle(.secondary)
                Button("Add day", systemImage: "plus") { model.editor = .day }
            }
            ForEach(progress.days, id: \.id) { day in
                DaySection(program: program, day: day, week: week)
            }
        }
        .sheet(item: $model.editor) { editor in
            NavigationStack {
                ProgramEditor(program: id, editor: editor)
            }
            .interactiveDismissDisabled(model.saving)
        }
    }
}

private struct DaySection: View {
    @Environment(TrainingModel.self) private var model
    let program: TrainingProgram
    let day: RecordValue
    let week: Int

    var body: some View {
        let training = program.day(day.id, week: week)
        let name = day["name"].text ?? ""
        let id = program.program.id
        Section {
            ForEach(training.exercises, id: \.id) { exercise in
                let plans = training.plans.filter { $0["exerciseId"].key == exercise.id && training.logs[$0.id] == nil }
                VStack(alignment: .leading, spacing: 6) {
                    Text(training.title(exercise)).font(.headline)
                    ForEach(plans, id: \.id) { plan in
                        Text(plan.summary(unit: exercise.unit)).font(.subheadline)
                    }
                    if !plans.isEmpty {
                        Button("Set manual goal") { model.editor = .goal(exercise, plans) }
                            .buttonStyle(.borderless)
                    }
                }
                if let index = training.exercises.firstIndex(of: exercise), index + 1 < training.exercises.count {
                    let next = training.exercises[index + 1]
                    let linked = exercise.has("supersetId") && exercise["supersetId"] == next["supersetId"]
                    Button(linked ? "Unlink superset" : "Superset with next", systemImage: linked ? "link.badge.plus" : "link") {
                        model.save { tx, stamp in
                            try tx.linkToNext(program: id, exercise: exercise.id, link: !linked, stamp)
                        }
                    }
                }
            }
            Button("Add exercise", systemImage: "plus") { model.editor = .exercise(day.id) }
                .accessibilityLabel("Add exercise to \(name)")
            if training.next != nil {
                Button("Start workout", systemImage: "play.fill") {
                    let dayID = day.id, number = week
                    model.save { tx, stamp in
                        try tx.startWorkout(program: id, day: dayID, week: number, stamp)
                    }
                }
                .accessibilityLabel("Start \(name)")
                .buttonStyle(.borderedProminent)
            } else if !training.plans.isEmpty {
                Label("All sets logged", systemImage: "checkmark.circle")
            }
        } header: {
            Text(name).font(.headline).textCase(nil)
        }
    }
}

private struct ProgramEditor: View {
    @Environment(TrainingModel.self) private var model
    let program: RecordKey
    let editor: Editor
    @State private var name = ""
    @State private var sets = 3
    @State private var range = "8-12"
    @State private var weight = ""
    @State private var unit = "kg"
    @State private var increment = "2.5"
    @State private var progression = "double_progression"
    @State private var reps = ""
    @State private var future = false
    @State private var index = 0

    var body: some View {
        @Bindable var model = model
        Form {
            switch editor {
            case .day:
                TextField("Day name", text: $name)
                Button("Save day") {
                    let title = name.trimmed, id = program
                    model.save { tx, stamp in try tx.addDay(program: id, name: title, stamp) }
                }.disabled(!name.validName)
            case .exercise(let day):
                TextField("Exercise name", text: $name)
                Stepper("\(sets) sets", value: $sets, in: 1...Limits.sets)
                LabeledContent("Rep range") { TextField("Rep range", text: $range).multilineTextAlignment(.trailing) }
                TextField("Starting weight", text: $weight).keyboardType(.decimalPad)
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
                Button("Save exercise") { saveExercise(day) }
                    .disabled(!name.validName || !validRange || weight.weight == nil || (increment.weight ?? .infinity) > 1000)
            case .goal(let exercise, let plans):
                Text(exercise["name"].text ?? "").font(.headline)
                Picker("Set", selection: $index) {
                    ForEach(plans.indices, id: \.self) { i in
                        Text(plans[i].summary(unit: exercise.unit)).tag(i)
                    }
                }
                TextField("Goal weight (\(exercise.unit))", text: $weight).keyboardType(.decimalPad)
                TextField("Goal reps", text: $reps).keyboardType(.numberPad)
                Toggle("Apply to future weeks", isOn: $future)
                Button("Save goal") {
                    let plan = plans[index].id, id = program, w = weight.weight, r = reps.reps, propagate = future
                    model.save { tx, stamp in
                        try tx.setGoal(program: id, plan: plan, weight: w, reps: r, future: propagate, stamp)
                    }
                }
                .disabled((weight.isEmpty && reps.isEmpty) || (!weight.isEmpty && weight.weight == nil)
                          || (!reps.isEmpty && reps.reps == nil))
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
        .alert("Couldn’t save", isPresented: $model.showFailure, presenting: model.retry) { retry in
            Button("Retry") { retry() }
            Button("Cancel", role: .cancel) { model.retry = nil }
        } message: { _ in Text("Your changes weren’t saved. Check your entries and free space.") }
    }

    private var validRange: Bool {
        guard let parsed = RepRange(range), !parsed.seconds, parsed.maximum <= Double(Limits.value),
              Int(exactly: parsed.maximum) != nil, Int(exactly: parsed.minimum) != nil else { return false }
        return range.utf16.count <= 40
    }

    private func saveExercise(_ day: RecordKey) {
        guard let start = weight.weight, let step = increment.weight else { return }
        let input: RecordValue = [
            "name": .string(name.trimmed), "metric": "weight_reps", "defaultSets": .integer(Int64(sets)),
            "repRange": .string(range), "startWeight": .numeric(start), "restSeconds": 90,
            "progression": ["unit": .string(unit), "increment": .numeric(step), "type": .string(progression)],
        ]
        let id = program
        model.save { tx, stamp in try tx.addExercise(program: id, day: day, input: input, stamp) }
    }
}

struct DismissKeyboard: View {
    var body: some View {
        Button("Done") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
    }
}
